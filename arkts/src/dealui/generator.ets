// UiDealGenerator — port of deal.ui.UiDealGenerator: the checked session
// source generation with the framework flattening and the view-tree emitters.

import {
  UiSpan, TypeRef, Expr, Literal, PathExpr, Unary, Binary, Has, Action, Node, Call,
  When, ForEach, View, PackClass, Contract, ChildrenContract, ParentContract,
  EventContract, CapabilityContract, Component, Token, DealClass, Handler,
  DealModule, RenderNode, CheckedProgram, UiField
} from './model';
import { UiDiagnostic } from './diagnostic';
import { CanonicalJson } from '../semantic/ir/canonical-json';
import { TokenType } from '../ast/token-type';
import { Lexer } from '../lexer/lexer';
import { ScanStatus, TemplateScanner } from '../lexer/template-scanner';
import { Token as DealToken } from '../lexer/token';
import { UiCheckedSource } from './checked-source';
import { UiRendererEvent, UiRendererProps } from './renderer-props';
import { DealType, TypeArray, TypeBoolean, TypeClass, TypeNull, TypeNullable,
  TypeFunc, TypeNumber, TypeString, TypeTable, TypeUndefined, TypeUnknown, Types } from '../types/types';

export class GeneratedAction {
  readonly action: Action;
  readonly payloadType: TypeRef | null;
  readonly captures: Map<string, TypeRef>;
  readonly typedEvent: UiRendererEvent | null;

  constructor(action: Action, payloadType: TypeRef | null,
              captures: Map<string, TypeRef>, typedEvent: UiRendererEvent | null = null) {
    this.typedEvent = typedEvent;
    this.action = action;
    this.payloadType = payloadType;
    this.captures = new Map<string, TypeRef>(captures);
  }
}

export class GeneratedOutput {
  readonly source: string;
  readonly appAugmentation: string;

  constructor(source: string, appAugmentation: string) {
    this.source = source;
    this.appAugmentation = appAugmentation;
  }
}

const FRAMEWORK_MODULES = ['core', 'store', 'actions', 'effects', 'interaction',
  'reconcile', 'session'];
const FLATTENED_CORE_IMPORT: string = 'import * as core from "./core";\n\n';

export class UiDealGenerator {
  private readonly program: CheckedProgram;
  private readonly framework: Map<string, string>;
  private readonly actions = new Map<number, GeneratedAction>();
  private readonly actionIds = new Map<string, number>();
  private readonly effectIds = new Map<string, number>();
  private actionSlot: number = 0;
  private localId: number = 0;
  private splitViews: boolean = false;
  private viewHelpers: string = '';

  constructor(program: CheckedProgram, framework: Map<string, string>) {
    this.program = program;
    this.framework = framework;
    let id = 0;
    program.updates.forEach((handler: Handler, action: string) => {
      this.actionIds.set(action, id++);
    });
    id = 0;
    program.effects.forEach((handler: Handler, action: string) => {
      this.effectIds.set(action, id++);
    });
  }

  static frameworkFromSources(sources: Map<string, string>, modules: Map<string, string>): Map<string, string> {
    const framework = new Map<string, string>();
    for (const name of FRAMEWORK_MODULES) {
      const id: string | undefined = modules.get(name);
      const source: string | undefined = id === undefined ? undefined : sources.get(id);
      if (id === undefined || source === undefined || id.endsWith('.d.deal')) {
        throw new Error('Missing supplied UI framework module: ' + name);
      }
      framework.set(name, source);
    }
    return framework;
  }

  static frameworkFromCheckedSource(checkedSource: UiCheckedSource, modules: Map<string, string>): Map<string, string> {
    const framework = new Map<string, string>();
    for (const name of FRAMEWORK_MODULES) {
      const id: string | undefined = modules.get(name);
      if (id === undefined || id.endsWith('.d.deal')) {
        throw new Error('Missing supplied UI framework module: ' + name);
      }
      framework.set(name, checkedSource.parserSourceOf(id));
    }
    return framework;
  }

  // The legacy flattener only removes the canonical core namespace import.
  // Validate every checked framework import against that exact layout before
  // discarding any namespace boundary. Source IDs, not names or bytes, identify
  // the provider selected by the checked closure.
  static validateFrameworkImports(framework: Map<string, string>, modules: Map<string, string>,
                                  checkedSource: UiCheckedSource): void {
    UiDealGenerator.frameworkCoreReferences(framework, modules, checkedSource, false);
  }

  private static frameworkCoreReferences(framework: Map<string, string>, modules: Map<string, string>,
                                         checkedSource: UiCheckedSource, strict: boolean): Map<string, Set<number>> {
    const references = new Map<string, Set<number>>();
    const core = modules.get('core');
    const seen = new Set<string>();
    for (const name of FRAMEWORK_MODULES) {
      const id = modules.get(name);
      const source = framework.get(name);
      if (id === undefined || source === undefined || seen.has(id)) {
        throw new Error('Inconsistent flattened framework module: ' + name);
      }
      seen.add(id);
      if (strict && (id.endsWith('.d.deal') || source !== checkedSource.parserSourceOf(id))) {
        throw new Error('Inconsistent checked framework source: ' + id);
      }
      const coreReferences = new Set<number>();
      const qualifiedMembers = new Set<number>();
      const memberNames = new Set<string>();
      for (const imported of checkedSource.imports(id)) {
        if (imported.alias !== 'core' || imported.specifier !== './core'
            || !UiDealGenerator.removesCoreImport(source, imported.startOffset)) {
          throw new Error('Unsupported flattened framework import: ' + id + ' -> ' + imported.specifier);
        }
        if (imported.target !== core) {
          throw new Error('Inconsistent flattened framework import: ' + id + ' -> '
            + imported.specifier + ' resolves to ' + imported.target + ', expected ' + core);
        }
        for (const reference of checkedSource.namespaceReferences(id, imported.alias)) {
          const text = source.substring(reference.startScalarOffset, reference.endScalarOffset);
          const tokens = new Lexer(text, id, false, true).tokenize().tokens;
          // Removing the qualifier is only supported for adjacent tokens. In
          // particular, retaining trivia after the dot could expose a newline
          // (or a line comment) at a statement boundary such as return.
          if (tokens.length !== 4 || tokens[0].type !== TokenType.IDENTIFIER
              || tokens[0].lexeme !== imported.alias || tokens[1].type !== TokenType.DOT
              || !UiDealGenerator.adjacent(tokens[0], tokens[1])
              || !UiDealGenerator.adjacent(tokens[1], tokens[2])) {
            throw new Error('Unsupported flattened framework namespace reference: ' + id
              + ':' + reference.startLine + ':' + reference.startColumn + ' (' + imported.alias + ')');
          }
          if (strict) {
            coreReferences.add(reference.startScalarOffset);
            qualifiedMembers.add(reference.startScalarOffset + tokens[2].startScalarOffset);
            memberNames.add(tokens[2].lexeme);
          }
        }
      }
      if (strict) {
        if (memberNames.size !== 0) {
          UiDealGenerator.rejectPotentialMemberShadowing(source, id, memberNames, qualifiedMembers, 0);
        }
        references.set(name, coreReferences);
      }
    }
    return references;
  }

  // Deliberately scope-independent: any matching identifier outside a proven
  // namespace occurrence could be a binding. Include interpolation code but
  // leave template text, string literals and comments out of the scan.
  private static rejectPotentialMemberShadowing(source: string, id: string, memberNames: Set<string>,
                                                qualifiedMembers: Set<number>, baseOffset: number): void {
    const tokens = new Lexer(source, id, false, true).tokenize().tokens;
    for (const token of tokens) {
      const start = token.startScalarOffset;
      if (token.type === TokenType.TEMPLATE_LITERAL) {
        const raw = source.substring(start, token.endScalarOffset());
        const scan = TemplateScanner.scan(raw, 1, true);
        for (const segment of scan.segments) {
          if (!segment.interpolation || segment.unterminated) continue;
          const expression = segment.start + 2;
          UiDealGenerator.rejectPotentialMemberShadowing(raw.substring(expression, segment.end), id,
            memberNames, qualifiedMembers, baseOffset + start + expression);
        }
      } else if (memberNames.has(source.substring(start, token.endScalarOffset()))
          && !qualifiedMembers.has(baseOffset + start)) {
        throw new Error('Potential shadowing of flattened framework member: ' + id + ' -> ' + token.lexeme);
      }
    }
  }

  generateSession(): GeneratedOutput {
    return this.generate(true, null, new Map<string, string>(), null);
  }

  // Passing the selected framework inventory opts into the additional session
  // bridges. This is independent of the schema digest opt-in.
  generateCheckedSession(checkedSource: UiCheckedSource, nominalSpecifiers: Map<string, string>,
                         schemaDigest: string | null,
                         sessionBridgeModules: Map<string, string> | null = null,
                         renderer: UiRendererProps | null = null): GeneratedOutput {
    let bridges: string = '';
    let frameworkReferences: Map<string, Set<number>> | null = null;
    const strictModules = sessionBridgeModules ?? renderer?.frameworkModules;
    if (strictModules !== undefined) {
      frameworkReferences = UiDealGenerator.frameworkCoreReferences(this.framework, strictModules, checkedSource, true);
      this.validateViewBindings();
    }
    if (sessionBridgeModules !== null) {
      const session: string | undefined = sessionBridgeModules.get('session');
      if (session === undefined || session.endsWith('.d.deal')) {
        throw new Error('Missing supplied UI framework module: session');
      }
      bridges = UiDealGenerator.sessionBridges(checkedSource, session);
    }
    return this.generate(true, checkedSource, nominalSpecifiers, schemaDigest, bridges, frameworkReferences, renderer);
  }

  private generate(sessionExports: boolean, checkedSource: UiCheckedSource | null,
                   nominalSpecifiers: Map<string, string>, schemaDigest: string | null,
                   sessionBridges: string = '', frameworkReferences: Map<string, Set<number>> | null = null,
                   renderer: UiRendererProps | null = null): GeneratedOutput {
    const app = UiDealGenerator.moduleName(this.program.dealSource);
    this.validateEffectPolicyTypes();
    const checkImports = new Map<string, string>();
    let out = '';
    out += 'import * as app from "./' + app + '";\n\n';
    out += 'export class UiAction {\n  slot: number;\n';
    this.actionIds.forEach((id: number, name: string) => {
      out += '  nominal' + id + '?: app.' + name + ';\n';
    });
    out += '}\n\nexport class UiStore {\n  lifecycle: store.StoreLifecycle;\n'
      + '  queue: UiAction[];\n}\n\nexport class EnqueueResult {\n  store: UiStore;\n'
      + '  accepted: boolean;\n  startDrain: boolean;\n}\n\nexport class DequeueResult {\n'
      + '  store: UiStore;\n  action: UiAction;\n'
      + '  present: boolean;\n}\n\nexport class Transition {\n  tree: core.ViewNode;\n'
      + '  plan: reconcile.Plan;\n'
      + '  store: UiStore;\n  effect: effects.EffectDescriptor;\n}\n\n';
    this.program.views.forEach((view: View) => {
      this.generateView(view, app, (text: string) => {
        out += text;
      }, renderer, checkImports);
    });
    out += this.viewHelpers;
    this.generateActionFactories(app, (text: string) => {
      out += text;
    }, renderer);
    this.generatePayloadTypes((text: string) => {
      out += text;
    });
    this.generateRouting(app, (text: string) => {
      out += text;
    });
    if (sessionExports) {
      if (checkedSource !== null) {
        out += this.generateCheckActions(checkedSource, nominalSpecifiers, checkImports);
        if (schemaDigest !== null) {
          out += 'export function bridgeSchemaDigest(): string { return ' + UiDealGenerator.quote(schemaDigest) + '; }\n';
        }
      }
      out += sessionBridges;
      out += 'export function bridgeSessionStatus(): SessionStatus '
        + '{ return {inFlight: 0, version: 1, fault: ""}; }\n'
        + 'export function bridgeSessionCommitted(current: SessionStatus): SessionStatus '
        + '{ return sessionCommitted(current); }\n'
        + 'export function bridgeSessionStarted(current: SessionStatus): SessionStatus '
        + '{ return sessionStarted(current); }\n'
        + 'export function bridgeSessionExited(current: SessionStatus): SessionStatus '
        + '{ return sessionExited(current); }\n'
        + 'export function bridgeSessionFailed(current: SessionStatus, message: string, '
        + 'effect: boolean): SessionStatus { return sessionFailed(current, message, effect); }\n'
        + 'export function bridgeReplacementReady(current: SessionStatus): boolean '
        + '{ return sessionReplacementReady(current); }\n';
      out += 'export function bridgeInitialState(): app.' + this.program.rootStateType
        + ' { return app.initialState(); }\n'
        + 'export function bridgeProp(name: string, kind: string, text: string, '
        + 'numeric: number, flag: boolean, slot: number): Prop { return { name: name, '
        + 'kind: kind, stringValue: text, numberValue: numeric, booleanValue: flag, '
        + 'actionSlot: slot, actionBindings: {} }; }\n'
        + 'export function bridgeNode(component: string, structural: string, '
        + 'keyKind: string, keyNumber: number, keyString: string, props: Prop[], '
        + 'children: ViewNode[]): ViewNode { return { component: component, '
        + 'structural: structural, keyKind: keyKind, keyNumber: keyNumber, '
        + 'keyString: keyString, props: props, children: children }; }\n';
      this.effectIds.forEach((id: number, name: string) => {
        const handler = this.program.effects.get(name) as Handler;
        const isAsync = this.program.deal.functions.get(handler.name)?.async === true;
        out += 'export ' + (isAsync ? 'async ' : '') + 'function bridgeEffect' + id
          + '(state: app.' + this.program.rootStateType + ', action: UiAction): '
          + (isAsync ? 'Promise<UiAction>' : 'UiAction') + ' { let value: app.'
          + name + ' | undefined = action.nominal' + this.actionIds.get(name)
          + '; if (value === undefined) { throw { name: "UI3002", '
          + 'message: "Missing action" }; } else { let result: app.'
          + handler.returnType + ' = ' + (isAsync ? 'await ' : '') + 'app.'
          + handler.name + '(state, value); return { slot: -1, nominal'
          + this.actionIds.get(handler.returnType) + ': result }; } }\n';
      });
      this.effectIds.forEach((id: number, name: string) => {
        const handler = this.program.effectFailures.get(name);
        if (handler === undefined) {
          return;
        }
        out += 'export function bridgeEffectFailure' + id + '(state: app.'
          + this.program.rootStateType + ', action: UiAction, message: string): UiAction '
          + '{ let value: app.' + name + ' | undefined = action.nominal'
          + this.actionIds.get(name) + '; if (value === undefined) { throw { name: '
          + '"UI3002", message: "Missing action" }; } else { let result: app.'
          + handler.returnType + ' = app.' + handler.name
          + '(state, value, message); return { slot: -1, nominal'
          + this.actionIds.get(handler.returnType) + ': result }; } }\n';
      });
    }
    out += 'export function main(): void { return; }\n';
    let augmentation = '';
    this.program.views.forEach((view: View) => {
      const scope = new Map<string, TypeRef>();
      for (let i = 0; i < view.parameters.length; i++) {
        const parameter = view.parameters[i];
        scope.set(parameter.name, new TypeRef(UiDealGenerator.simple(parameter.type.name),
          parameter.type.optional, parameter.type.array()));
      }
      this.appendForEachAccessors(view.nodes, scope, new Set<number>(),
        (text: string) => {
          augmentation += text;
        });
    });
    let imports: string = '';
    checkImports.forEach((specifier: string, alias: string) => {
      imports += 'import * as ' + alias + ' from ' + UiDealGenerator.quote(specifier) + ';\n';
    });
    const flattened = this.flattenFramework(out, frameworkReferences);
    return new GeneratedOutput(imports + flattened, augmentation);
  }

  private static sessionBridges(checkedSource: UiCheckedSource, session: string): string {
    const visibility = checkedSource.handlerSignature(session, 'frameVisibility');
    const clock = visibility?.returnType;
    if (!(clock instanceof TypeClass) || clock.providerModule !== session || clock.name !== 'FrameClock'
        || checkedSource.declaration(clock)?.exported !== true
        || !Types.equals(visibility, new TypeFunc([TypeBoolean.INSTANCE], clock, false))) {
      throw new Error('Invalid checked session bridge target: ' + session + ' -> frameVisibility');
    }
    const sample = checkedSource.handlerSignature(session, 'frameSample');
    if (!Types.equals(sample, new TypeFunc([clock, TypeNumber.INSTANCE], clock, false))) {
      throw new Error('Invalid checked session bridge target: ' + session + ' -> frameSample');
    }
    const payload = checkedSource.handlerSignature(session, 'payloadNumber');
    if (!Types.equals(payload, new TypeFunc([TypeString.INSTANCE], TypeNumber.INSTANCE, false))) {
      throw new Error('Invalid checked session bridge target: ' + session + ' -> payloadNumber');
    }
    // Like the SessionStatus bridges, reference the selected module's names in
    // their flattened form. Keep the behavior in the supplied session source.
    return 'export function bridgePayloadNumber(text: string): number { return payloadNumber(text); }\n'
      + 'export function bridgeFrameVisibility(visible: boolean): FrameClock { return frameVisibility(visible); }\n'
      + 'export function bridgeFrameSample(current: FrameClock, now: number): FrameClock { return frameSample(current,now); }\n';
  }

  private generateCheckActions(checkedSource: UiCheckedSource, nominalSpecifiers: Map<string, string>,
                               imports: Map<string, string>): string {
    const appSource: string = this.program.dealSource;
    let source: string = 'export function checkHandlerCount(): number { return '
      + this.actionIds.size + '; }\n';
    this.actionIds.forEach((id: number, name: string) => {
      const handler: Handler | undefined = this.program.updates.get(name);
      if (handler === undefined) throw new Error('Missing update handler for slot ' + id);
      const signature = checkedSource.handlerSignature(appSource, handler.name);
      if (signature === null || signature.paramTypes.length !== 2) {
        throw new Error('Missing checked update signature: ' + handler.name);
      }
      const action: DealType = signature.paramTypes[1];
      // Routing emits app.<name>; its label is not evidence of nominal identity.
      if (!(action instanceof TypeClass) || action.providerModule !== appSource || action.name !== name) {
        throw new UiDiagnostic('UI2053', 'Missing event nominal declaration', appSource, 1, 1);
      }
      const sample: string = this.checkSample(action, checkedSource, [], nominalSpecifiers, imports);
      source += 'export function checkAction_' + id + '(): UiAction { return {slot: -1, nominal'
        + id + ': ' + sample + '}; }\n';
    });
    return source;
  }

  private checkSample(type: DealType, checkedSource: UiCheckedSource, active: TypeClass[],
                      nominalSpecifiers: Map<string, string>, imports: Map<string, string>): string {
    // These are outer qualifiers only. An array of nullable elements is an array.
    if (type instanceof TypeNullable) {
      return type.admitsNull || type.inner instanceof TypeNull ? 'null' : 'undefined';
    }
    if (type instanceof TypeArray) return '[]';
    if (type instanceof TypeNumber) return '1';
    if (type instanceof TypeBoolean) return 'true';
    if (type instanceof TypeString) return '"12"';
    if (type instanceof TypeUnknown || type instanceof TypeNull) return 'null';
    if (type instanceof TypeUndefined) return 'undefined';
    if (type instanceof TypeTable) return '{}';
    const appSource: string = this.program.dealSource;
    if (!(type instanceof TypeClass)) {
      throw new UiDiagnostic('UI2053', 'Missing event nominal declaration', appSource, 1, 1);
    }
    if (active.some((ancestor: TypeClass) => Types.equals(ancestor, type))) {
      throw new UiDiagnostic('UI2053', 'Synthetic event has a required recursive type', appSource, 1, 1);
    }
    const declaration = checkedSource.declaration(type);
    if (declaration === null || (active.length === 0 && !declaration.exported)) {
      throw new UiDiagnostic('UI2053', 'Missing event nominal declaration', appSource, 1, 1);
    }
    const provider: string | null = type.providerModule;
    if (provider !== null && provider.endsWith('.d.deal')) {
      // A HOST class constructor is available only in an artifact with a
      // direct import occurrence for its defining declaration.
      const specifier: string | undefined = nominalSpecifiers.get(provider);
      if (specifier === undefined || !declaration.exported) {
        throw new UiDiagnostic('UI2053', 'Missing nominal declaration: ' + provider, appSource, 1, 1);
      }
      const alias: string = 'UiModule_' + CanonicalJson.sha256Hex(specifier).substring(0, 16);
      const prior: string | undefined = imports.get(alias);
      if (prior !== undefined && prior !== specifier) throw new Error('Conflicting nominal alias');
      imports.set(alias, specifier);
    }
    active.push(type);
    const fields: string[] = [];
    for (const field of declaration.fields) {
      if (!field.optional) {
        fields.push(field.name + ': '
          + this.checkSample(field.type, checkedSource, active, nominalSpecifiers, imports));
      }
    }
    active.pop();
    return '{' + fields.join(', ') + '}';
  }

  // Generated view code uses these namespace aliases before flattening. A
  // user binding of the same name cannot safely share that lexical layout.
  private validateViewBindings(): void {
    this.program.views.forEach((view: View) => {
      for (const parameter of view.parameters) UiDealGenerator.validateViewBinding(parameter.name);
      UiDealGenerator.validateNodeBindings(view.nodes);
    });
  }

  private static validateViewBinding(name: string): void {
    if (name === 'core' || name === 'store' || name === 'actions' || name === 'effects' || name === 'reconcile') {
      throw new Error('Unsupported flattened view binding: ' + name);
    }
  }

  private static validateNodeBindings(nodes: Node[]): void {
    for (const node of nodes) {
      if (node instanceof ForEach) {
        UiDealGenerator.validateViewBinding(node.item.name);
        UiDealGenerator.validateNodeBindings(node.children);
      } else if (node instanceof Call) {
        UiDealGenerator.validateNodeBindings(node.children);
      } else if (node instanceof When) {
        UiDealGenerator.validateNodeBindings(node.thenNodes);
        UiDealGenerator.validateNodeBindings(node.elseNodes);
      }
    }
  }

  private flattenFramework(generatedSource: string, frameworkReferences: Map<string, Set<number>> | null): string {
    let source = 'import * as app from "./' + UiDealGenerator.moduleName(this.program.dealSource)
      + '";\n\n';
    for (let m = 0; m < FRAMEWORK_MODULES.length; m++) {
      const module = FRAMEWORK_MODULES[m];
      const value = this.framework.get(module) as string;
      const references = frameworkReferences === null ? null : frameworkReferences.get(module);
      if (references === undefined) throw new Error('Missing checked framework references: ' + module);
      source += UiDealGenerator.flattenCode(value, module, references) + '\n';
      if (references !== null && references.size !== 0) {
        throw new Error('Unsupported flattened framework namespace references: ' + module);
      }
    }
    const body: string = generatedSource.substring(generatedSource.indexOf('\n') + 1);
    return source + UiDealGenerator.flattenCode(body, null);
  }

  private static flattenedName(namespace: string, name: string): string {
    if (namespace === 'store') {
      if (name === 'finish') return 'lifecycleFinish';
      if (name === 'reject') return 'lifecycleReject';
      if (name === 'dispose') return 'lifecycleDispose';
    }
    return namespace === 'actions' && name === 'route' ? 'actionRoute' : name;
  }

  private static adjacent(left: DealToken, right: DealToken): boolean {
    return left.endScalarOffset() === right.startScalarOffset;
  }

  private static removesCoreImport(source: string, start: number): boolean {
    return source.startsWith(FLATTENED_CORE_IMPORT, start);
  }

  // Edit only the token ranges needed by the legacy flattened layout. Keep
  // the source between edits verbatim, including decoded-and-reserialized UI
  // values, framework literals, comments and significant line breaks.
  private static flattenCode(source: string, frameworkModule: string | null,
                             checkedReferences: Set<number> | null = null, baseOffset: number = 0): string {
    const tokens: DealToken[] = new Lexer(source, frameworkModule ?? '<generated>', false, true).tokenize().tokens;
    const output: string[] = [];
    let copied: number = 0;
    for (let i: number = 0; i + 1 < tokens.length; i++) {
      const token: DealToken = tokens[i];
      const next: DealToken = tokens[i + 1];
      let start: number = token.startScalarOffset;
      let end: number = start;
      let replacement: string = '';
      if (start < copied) continue;
      if (frameworkModule !== null && token.type === TokenType.IMPORT && UiDealGenerator.removesCoreImport(source, start)) {
        end = start + FLATTENED_CORE_IMPORT.length;
      } else if (token.type === TokenType.TEMPLATE_LITERAL) {
        const raw: string = source.substring(start, token.endScalarOffset());
        replacement = UiDealGenerator.flattenTemplate(raw, frameworkModule, checkedReferences, baseOffset + start);
        end = token.endScalarOffset();
      } else if (frameworkModule !== null && token.type === TokenType.EXPORT
          && source.charAt(token.endScalarOffset()) === ' '
          && (next.type === TokenType.FUNCTION || next.type === TokenType.CLASS || next.type === TokenType.ASYNC
            || next.type === TokenType.LET || next.type === TokenType.CONST)) {
        end = token.endScalarOffset() + 1;
      } else if (frameworkModule !== null && token.type === TokenType.FUNCTION && next.type === TokenType.IDENTIFIER) {
        const name: string = UiDealGenerator.flattenedName(frameworkModule, next.lexeme);
        if (name !== next.lexeme && tokens[i + 2].type === TokenType.LPAREN) {
          start = next.startScalarOffset;
          end = next.endScalarOffset();
          replacement = name;
        }
      } else if (token.type === TokenType.IDENTIFIER && next.type === TokenType.DOT
          && token.endScalarOffset() === next.startScalarOffset
          && (i === 0 || tokens[i - 1].type !== TokenType.DOT)
          && (token.lexeme === 'core' || (frameworkModule === null && (token.lexeme === 'store'
            || token.lexeme === 'actions' || token.lexeme === 'effects' || token.lexeme === 'reconcile')))) {
        // The opt-in framework path may erase only proven namespace references.
        // Offsets include each enclosing template's raw interpolation origin.
        if (checkedReferences !== null && !checkedReferences.delete(baseOffset + start)) {
          throw new Error('Unsupported flattened framework core reference: ' + frameworkModule
            + ' at offset ' + (baseOffset + start));
        }
        end = next.endScalarOffset();
        const member: DealToken = tokens[i + 2];
        const name: string = UiDealGenerator.flattenedName(token.lexeme, member.lexeme);
        if (name !== member.lexeme && member.type === TokenType.IDENTIFIER && end === member.startScalarOffset) {
          end = member.endScalarOffset();
          replacement = name;
        }
      }
      if (end > start) {
        output.push(source.substring(copied, start), replacement);
        copied = end;
      }
    }
    output.push(source.substring(copied));
    return output.join('');
  }

  private static flattenTemplate(raw: string, frameworkModule: string | null,
                                 checkedReferences: Set<number> | null, baseOffset: number): string {
    const scan = TemplateScanner.scan(raw, 1, true);
    if (scan.status !== ScanStatus.TERMINATED || scan.endIndex !== raw.length) return raw;
    const output: string[] = [];
    let copied: number = 0;
    for (const segment of scan.segments) {
      if (!segment.interpolation || segment.unterminated) continue;
      const start: number = segment.start + 2;
      output.push(raw.substring(copied, start),
        UiDealGenerator.flattenCode(raw.substring(start, segment.end), frameworkModule,
          checkedReferences, baseOffset + start));
      copied = segment.end;
    }
    output.push(raw.substring(copied));
    return output.join('');
  }

  private generateView(view: View, app: string, out: (text: string) => void,
                       renderer: UiRendererProps | null, imports: Map<string, string>): void {
    let text = 'export function view_' + view.name + '(identityPrefix: string';
    for (let i = 0; i < view.parameters.length; i++) {
      text += ', ';
      const parameter = view.parameters[i];
      text += parameter.name + ': ' + (renderer === null ? this.qualifiedType(parameter.type, app)
        : renderer.stateTypeText);
    }
    text += '): core.ViewNode {\n  let nodes: core.ViewNode[] = [];\n';
    out(text);
    const scope = new Map<string, TypeRef>();
    for (let i = 0; i < view.parameters.length; i++) {
      scope.set(view.parameters[i].name, view.parameters[i].type);
    }
    this.emitNodes(view.nodes, 'nodes', '" + identityPrefix + "', 'core.noKey()', app, 1,
      scope, out, renderer, imports);
    out('  return nodes[0];\n}\n\n');
  }

  private emitNodes(nodes: Node[], target: string, identity: string, key: string,
                    app: string, indent: number, scope: Map<string, TypeRef>,
                    out: (text: string) => void, renderer: UiRendererProps | null,
                    imports: Map<string, string>): void {
    let index = 0;
    for (let i = 0; i < nodes.length; i++) {
      const node = nodes[i];
      const structural = identity + '/' + index++;
      const pad = UiDealGenerator.repeat('  ', indent);
      if (node instanceof Call) {
        const call = node as Call;
        const view = this.program.views.get(UiDealGenerator.simple(call.name));
        if (view !== undefined && !this.program.components.has(call.name)) {
          let text = pad + target + '[' + target + '.length] = view_' + view.name
            + '("' + structural + '"';
          for (let j = 0; j < view.parameters.length; j++) {
            text += ', ';
            text += this.expr(call.arguments_.get(view.parameters[j].name) as Expr, app);
          }
          text += ');\n';
          out(text);
          continue;
        }
        const local = this.localId++;
        const props = 'props' + local;
        const children = 'children' + local;
        out(pad + 'let ' + props + ': core.Prop[] = [];\n');
        call.arguments_.forEach((argument: Expr, name: string) => {
          let value: string;
          if (argument instanceof Action) {
            const action = argument as Action;
            const slot = this.actionSlot++;
            const typedEvent = renderer !== null && renderer.typedEvents
              ? renderer.bindEvent(call, name, action, (field: Expr) => this.expr(field, app, true), imports) : null;
            const legacyPayload = typedEvent === null
              ? this.event(this.program.components.get(call.name) as Component, name).payload : null;
            const captures = new Map<string, TypeRef>();
            scope.forEach((type: TypeRef, binding: string) => {
              let referenced = false;
              action.fields.forEach((e: Expr) => {
                if (this.references(e, binding)) {
                  referenced = true;
                }
              });
              if (referenced) {
                captures.set(binding, type);
              }
            });
            this.actions.set(slot, new GeneratedAction(action, legacyPayload,
              new Map<string, TypeRef>(captures), typedEvent));
            const names: string[] = [];
            captures.forEach((type: TypeRef, n: string) => {
              names.push(n + ': ' + n);
            });
            value = 'core.boundActionProp("' + name + '", ' + slot + ', {'
              + names.join(', ') + '})';
          } else if (renderer !== null && renderer.structuredProps) {
            const rendered = renderer.emit(call, name, argument, local, this.expr(argument, app, true), imports);
            this.viewHelpers += rendered.helper;
            value = rendered.value;
          } else {
            const type = this.expressionType(argument, scope);
            let factory: string;
            const simple = UiDealGenerator.simple(type.name);
            if (simple === 'number') {
              factory = 'numberProp';
            } else if (simple === 'boolean') {
              factory = 'booleanProp';
            } else if (simple === 'string') {
              factory = 'stringProp';
            } else {
              factory = 'tokenProp';
            }
            const expression = argument instanceof PathExpr
              && this.program.tokens.has((argument as PathExpr).parts.join('.'))
              ? '"' + (argument as PathExpr).parts.join('.') + '"'
              : this.expr(argument, app);
            value = 'core.' + factory + '("' + name + '", ' + expression + ')';
          }
          out(pad + props + '[' + props + '.length] = ' + value + ';\n');
        });
        if (this.splitViews && call.children.length > 0) {
          const helper = 'viewChildren' + local;
          let text = pad + 'let ' + children + ': core.ViewNode[] = ' + helper
            + '("' + structural + '", ' + key;
          let body = 'function ' + helper + '(identityPrefix: string, parentKey: core.Key';
          scope.forEach((type: TypeRef, binding: string) => {
            text += ', ' + binding;
            body += ', ' + binding + ': ' + this.qualifiedType(type, app);
          });
          text += ');\n';
          body += '): core.ViewNode[] {\n  let nodes: core.ViewNode[] = [];\n';
          out(text);
          this.emitNodes(call.children, 'nodes', '" + identityPrefix + "', 'parentKey',
            app, 1, scope, (t: string) => {
              body += t;
            }, renderer, imports);
          body += '  return nodes;\n}\n\n';
          this.viewHelpers += body;
        } else {
          out(pad + 'let ' + children + ': core.ViewNode[] = [];\n');
          this.emitNodes(call.children, children, structural, key, app, indent, scope,
            out, renderer, imports);
        }
        out(pad + target + '[' + target + '.length] = core.node("' + call.name + '", "'
          + structural + '", ' + key + ', ' + props + ', ' + children + ');\n');
      } else if (node instanceof When) {
        const when = node as When;
        out(pad + 'if (' + this.expr(when.condition, app) + ') {\n');
        this.emitNodes(when.thenNodes, target, structural + '/then', key, app, indent + 1,
          scope, out, renderer, imports);
        out(pad + '} else {\n');
        this.emitNodes(when.elseNodes, target, structural + '/else', key, app, indent + 1,
          scope, out, renderer, imports);
        out(pad + '}\n');
      } else {
        const each = node as ForEach;
        out(pad + 'for (let ' + each.item.name + ' of app.uiItems' + each.span.line + '('
          + each.source.parts[0] + ')) {\n');
        const keyType = this.fieldType(each.item.type, each.key);
        const keyExpr = UiDealGenerator.simple(keyType.name) === 'number'
          ? 'core.numberKey(' + this.expr(each.key, app) + ')'
          : 'core.stringKey(' + this.expr(each.key, app) + ')';
        const nested = new Map<string, TypeRef>(scope);
        nested.set(each.item.name, each.item.type);
        this.emitNodes(each.children, target, structural + '/item', keyExpr, app,
          indent + 1, nested, out, renderer, imports);
        out(pad + '}\n');
      }
    }
  }

  private generatePayloadTypes(out: (text: string) => void): void {
    this.actions.forEach((generated: GeneratedAction, slot: number) => {
      const payloadType = generated.payloadType;
      const typed = generated.typedEvent;
      const kind = typed === null ? (payloadType === null ? 'none' : UiDealGenerator.simple(payloadType.name)) : typed.kind;
      if (typed !== null && kind === 'json') {
        out('export function decodePayload_' + slot + '(text: string): ' + typed.typeText + ' { return JSON.parse(text); }\n');
      }
      out('export function payloadType_' + slot + '(): string { return "' + kind
        + '"; }\n');
    });
    out('\n');
  }

  private generateActionFactories(app: string, out: (text: string) => void,
                                  renderer: UiRendererProps | null): void {
    this.actions.forEach((generated: GeneratedAction, slot: number) => {
      const action = generated.action;
      const id = this.actionIds.get(UiDealGenerator.simple(action.name)) as number;
      const payloadType = generated.payloadType;
      let text = 'export function action_' + slot + '(bindings: Record<string, unknown>';
      const typed = generated.typedEvent;
      if (typed !== null) {
        if (typed.typeText !== null) text += ', payload: ' + typed.typeText;
      } else if (payloadType !== null) {
        text += ', payload: ' + this.dealType(payloadType);
      }
      text += '): UiAction {\n';
      generated.captures.forEach((type: TypeRef, key: string) => {
        // The structured path only permits one state binding, already resolved
        // to its exported application class. Do not reuse its authored view alias.
        const captureType = renderer === null ? this.qualifiedType(type,
          UiDealGenerator.moduleName(this.program.dealSource)) : renderer.stateTypeText;
        text += '  let ' + key + ': ' + captureType + ' = bindings.' + key
          + ' as ' + captureType + ';\n';
      });
      text += '  return { slot: ' + slot + ', nominal' + id + ': {';
      const declaration = this.program.deal.classes.get(
        UiDealGenerator.simple(action.name)) as DealClass;
      let first = true;
      action.fields.forEach((value: Expr, field: string) => {
        if (!first) {
          text += ', ';
        }
        first = false;
        text += field + ': ';
        if (typed !== null) {
          text += this.expr(value, app, true);
        } else if (this.containsPayload(value)) {
          text += this.payloadExpr(value);
        } else {
          text += this.expr(value, UiDealGenerator.moduleName(this.program.dealSource));
        }
      });
      declaration.fields.forEach((field: UiField, fieldName: string) => {
        if (!action.fields.has(fieldName)) {
          throw new Error('Missing action field ' + fieldName);
        }
      });
      text += '} };\n}\n\n';
      out(text);
    });
  }

  private generateRouting(app: string, out: (text: string) => void): void {
    let text = '';
    text += 'export function initialStore(): UiStore { return {lifecycle: {disposed: false, '
      + 'draining: false, revision: 0}, queue: []}; }\n'
      + 'export function initial(state: app.' + this.program.rootStateType
      + ', current: UiStore): Transition { let tree: core.ViewNode = view_'
      + this.program.title + '("' + this.program.title
      + '", state); return { tree: tree, plan: reconcile.plan(null, tree), store: current, '
      + 'effect: effects.none() }; }\n'
      + 'export function enqueue(current: UiStore, action: UiAction): EnqueueResult '
      + '{ let decision: store.QueueDecision = store.enqueueDecision(current.lifecycle); '
      + 'if (!decision.accepted) { return { store: current, accepted: false, '
      + 'startDrain: false }; } let queue: UiAction[] = []; for (let queued of '
      + 'current.queue) { queue[queue.length] = queued; } queue[queue.length] = action; '
      + 'return { store: { lifecycle: store.beginDrain(current.lifecycle), queue: queue }, '
      + 'accepted: true, startDrain: decision.startDrain }; }\n'
      + 'export function dequeue(current: UiStore): DequeueResult { if '
      + '(current.queue.length === 0) { return { store: current, action: {slot: -1}, '
      + 'present: false }; } let action: UiAction = current.queue[0]; let queue: '
      + 'UiAction[] = []; let i: number = 1; while (i < current.queue.length) { '
      + 'queue[queue.length] = current.queue[i]; i = i + 1; } return { store: '
      + '{ lifecycle: current.lifecycle, queue: queue }, action: action, present: '
      + 'true }; }\n'
      + 'export function complete(current: UiStore, action: UiAction): EnqueueResult '
      + '{ let descriptor: effects.CompletionDescriptor = '
      + 'effects.completion(current.lifecycle.disposed, action.slot); if '
      + '(!descriptor.accepted) { return { store: current, accepted: false, startDrain: '
      + 'false }; } return enqueue(current, action); }\n'
      + 'export function finish(current: UiStore): UiStore { return { lifecycle: '
      + 'store.finish(current.lifecycle), queue: current.queue }; }\n'
      + 'export function reject(current: UiStore): UiStore { return { lifecycle: '
      + 'store.reject(current.lifecycle), queue: current.queue }; }\n'
      + 'export function dispose(current: UiStore): UiStore { let queue: UiAction[] = '
      + '[]; return { lifecycle: store.dispose(current.lifecycle), queue: queue }; }\n\n'
      + 'export function route(action: UiAction): actions.Route {\n';
    this.actionIds.forEach((id: number, name: string) => {
      const effect = this.effectIds.has(name) ? this.effectIds.get(name) as number : -1;
      const completion = effect < 0 ? -1 : this.actionIds.get(
        (this.program.effects.get(name) as Handler).returnType) as number;
      text += '  let nominal' + id + ': app.' + name + ' | undefined = action.nominal'
        + id + '; if (nominal' + id + ' !== undefined) { return actions.route(' + id
        + ', ' + id + ', ' + effect + ', ' + completion + '); }\n';
    });
    text += '  return actions.noRoute();\n}\n\n'
      + 'export function validateAction(action: UiAction): actions.Route { let matches: '
      + 'number = 0;\n';
    this.actionIds.forEach((id: number, name: string) => {
      text += '  let valid' + id + ': app.' + name + ' | undefined = action.nominal' + id
        + '; if (valid' + id + ' !== undefined) { matches = matches + 1; }\n';
    });
    text += '  let routeValue: actions.Route = route(action); if (matches !== 1 || '
      + 'routeValue.actionId < 0) { throw { name: "UI3004", message: "Malformed '
      + 'nominal action" }; } return routeValue;\n}\n\n'
      + 'export function nextState(state: app.' + this.program.rootStateType
      + ', action: UiAction): app.' + this.program.rootStateType + ' {\n'
      + '  let routeValue: actions.Route = validateAction(action);\n  let candidate: app.'
      + this.program.rootStateType + ' = state;\n';
    let first = true;
    this.actionIds.forEach((id: number, name: string) => {
      const handler = this.program.updates.get(name) as Handler;
      text += (first ? '  if' : '  else if') + ' (routeValue.updateId === ' + id
        + ') { let value: app.' + name + ' | undefined = action.nominal' + id
        + '; if (value === undefined) { throw { name: "UI3002", message: "Missing '
        + 'nominal action" }; } else { candidate = app.' + handler.name
        + '(state, value); } }\n';
      first = false;
    });
    if (first) {
      text += '  throw { name: "UI3001", message: "Unknown closed action" };\n';
    } else {
      text += '  else { throw { name: "UI3001", message: "Unknown closed action" }; }\n';
    }
    text += '  return candidate;\n}\n\n'
      + 'export function transitionFromCandidate(candidate: app.'
      + this.program.rootStateType + ', previous: core.ViewNode | null, current: UiStore, '
      + 'action: UiAction): Transition {\n'
      + '  let routeValue: actions.Route = validateAction(action);\n'
      + '  let nextStore: UiStore = { lifecycle: store.commit(current.lifecycle), queue: '
      + 'current.queue };\n'
      + '  let tree: core.ViewNode = view_' + this.program.title + '("'
      + this.program.title + '", candidate);\n'
      + '  let planValue: reconcile.Plan = reconcile.plan(previous, tree);\n'
      + '  let effect: effects.EffectDescriptor = effects.none();\n'
      + '  if (actions.hasEffect(routeValue)) { effect = effects.start(routeValue.effectId, '
      + 'action.slot, nextStore.lifecycle.revision); }\n'
      + '  return { tree: tree, plan: planValue, store: nextStore, effect: effect };\n}\n\n'
      + 'export function effectCommand(state: app.' + this.program.rootStateType
      + ', action: UiAction): effects.EffectCommand {\n'
      + '  let routeValue: actions.Route = validateAction(action);\n';
    first = true;
    this.program.effectPolicies.forEach((handler: Handler, name: string) => {
      const id = this.actionIds.get(name) as number;
      text += (first ? '  if' : '  else if') + ' (routeValue.actionId === ' + id
        + ') { let value: app.' + name + ' | undefined = action.nominal' + id
        + '; if (value === undefined) { throw { name: "UI3002", message: "Missing '
        + 'nominal action" }; } else { let command: app.EffectCommand = app.'
        + handler.name + '(state, value); return { operation: command.operation, key: '
        + 'command.key, delayMillis: command.delayMillis, cancellationMode: '
        + 'command.cancellationMode }; } }\n';
      first = false;
    });
    text += '  return effects.startCommand("", 0, "none");\n}\n\n';
    out(text);
  }

  private appendForEachAccessors(nodes: Node[], scope: Map<string, TypeRef>,
                                 lines: Set<number>, out: (text: string) => void): void {
    for (let i = 0; i < nodes.length; i++) {
      const node = nodes[i];
      if (node instanceof ForEach) {
        const each = node as ForEach;
        const root = each.source.parts[0];
        const rootType = scope.get(root);
        if (rootType === undefined) {
          throw new Error('Unknown iteration scope ' + root);
        }
        if (!lines.has(each.span.line)) {
          lines.add(each.span.line);
          out('\nexport function uiItems' + each.span.line + '(' + root + ': '
            + this.dealType(rootType) + '): '
            + UiDealGenerator.simple(each.item.type.name) + '[] { return '
            + each.source.parts.join('.') + '; }\n');
        }
        const nested = new Map<string, TypeRef>(scope);
        nested.set(each.item.name, each.item.type);
        this.appendForEachAccessors(each.children, nested, lines, out);
      } else if (node instanceof Call) {
        this.appendForEachAccessors((node as Call).children, scope, lines, out);
      } else if (node instanceof When) {
        const when = node as When;
        this.appendForEachAccessors(when.thenNodes, scope, lines, out);
        this.appendForEachAccessors(when.elseNodes, scope, lines, out);
      }
    }
  }

  private expressionType(expression: Expr, scope: Map<string, TypeRef>): TypeRef {
    if (expression instanceof Literal) {
      return new TypeRef((expression as Literal).type, false, false);
    }
    if (expression instanceof PathExpr) {
      const path = expression as PathExpr;
      if (path.parts[0] === 'payload') {
        return new TypeRef('string', false, false);
      }
      const token = this.program.tokens.get(path.parts.join('.'));
      if (token !== undefined) {
        return token.type;
      }
      const root = scope.get(path.parts[0]);
      if (root !== undefined) {
        return this.pathType(root, path.parts.slice(1));
      }
    }
    if (expression instanceof Has) {
      return new TypeRef('boolean', false, false);
    }
    if (expression instanceof Unary) {
      const unary = expression as Unary;
      if (unary.operator === '!') {
        return new TypeRef('boolean', false, false);
      }
      return this.expressionType(unary.operand, scope);
    }
    if (expression instanceof Binary) {
      const binary = expression as Binary;
      if (binary.operator === '&&' || binary.operator === '||'
          || binary.operator === '===' || binary.operator === '!=='
          || binary.operator === '<' || binary.operator === '<='
          || binary.operator === '>' || binary.operator === '>=') {
        return new TypeRef('boolean', false, false);
      }
      if (binary.operator === '+' || binary.operator === '-' || binary.operator === '*'
          || binary.operator === '/') {
        return this.expressionType(binary.left, scope);
      }
      throw new Error('Unknown UI expression operator ' + binary.operator);
    }
    throw new Error('Unknown UI expression type');
  }

  private fieldType(root: TypeRef, path: PathExpr): TypeRef {
    return this.pathType(root, path.parts.slice(1));
  }

  private pathType(root: TypeRef, fields: string[]): TypeRef {
    let current = root;
    for (let i = 0; i < fields.length; i++) {
      const field = fields[i];
      const clazz = this.program.deal.classes.get(
        UiDealGenerator.simple(current.name)) as DealClass;
      current = (clazz.fields.get(field) as UiField).type;
    }
    return current;
  }

  private expr(expression: Expr, app: string, checkedRenderer: boolean = false): string {
    if (expression instanceof Literal) {
      const literal = expression as Literal;
      if (literal.value === null) {
        return 'null';
      }
      if (checkedRenderer && typeof literal.value === 'boolean') {
        return literal.value ? 'true' : 'false';
      }
      if (typeof literal.value === 'string') {
        return UiDealGenerator.quote(literal.value as string);
      }
      return UiDealGenerator.doubleText(literal.value as number);
    }
    if (expression instanceof PathExpr) {
      return (expression as PathExpr).parts.join('.');
    }
    if (expression instanceof Has) {
      const parts = (expression as Has).path.parts;
      return 'Object.hasOwn(' + parts.slice(0, parts.length - 1).join('.')
        + ', ' + UiDealGenerator.quote(parts[parts.length - 1]) + ')';
    }
    if (expression instanceof Unary) {
      const unary = expression as Unary;
      return unary.operator + '(' + this.expr(unary.operand, app, checkedRenderer) + ')';
    }
    if (expression instanceof Binary) {
      const binary = expression as Binary;
      return '(' + this.expr(binary.left, app, checkedRenderer) + ' ' + binary.operator + ' '
        + this.expr(binary.right, app, checkedRenderer) + ')';
    }
    throw new Error('Action expression is not a value expression');
  }

  private event(component: Component, prop: string): EventContract {
    for (let i = 0; i < component.contracts.length; i++) {
      const contract = component.contracts[i];
      if (contract instanceof EventContract
          && (contract as EventContract).prop === prop) {
        return contract as EventContract;
      }
    }
    throw new Error('Missing checked event contract ' + component.name + '.' + prop);
  }

  private payloadExpr(expression: Expr): string {
    if (expression instanceof PathExpr
        && (expression as PathExpr).parts[0] === 'payload') {
      return 'payload';
    }
    if (expression instanceof Unary) {
      const unary = expression as Unary;
      return unary.operator + '(' + this.payloadExpr(unary.operand) + ')';
    }
    if (expression instanceof Binary) {
      const binary = expression as Binary;
      return '(' + this.payloadExpr(binary.left) + ' ' + binary.operator + ' '
        + this.payloadExpr(binary.right) + ')';
    }
    return this.expr(expression, UiDealGenerator.moduleName(this.program.dealSource));
  }

  private references(expression: Expr, root: string): boolean {
    if (expression instanceof PathExpr) {
      return (expression as PathExpr).parts[0] === root;
    }
    if (expression instanceof Unary) {
      return this.references((expression as Unary).operand, root);
    }
    if (expression instanceof Binary) {
      const binary = expression as Binary;
      return this.references(binary.left, root) || this.references(binary.right, root);
    }
    if (expression instanceof Has) {
      return this.references((expression as Has).path, root);
    }
    return false;
  }

  private containsPayload(expression: Expr): boolean {
    if (expression instanceof PathExpr) {
      return (expression as PathExpr).parts[0] === 'payload';
    }
    if (expression instanceof Unary) {
      return this.containsPayload((expression as Unary).operand);
    }
    if (expression instanceof Binary) {
      const binary = expression as Binary;
      return this.containsPayload(binary.left) || this.containsPayload(binary.right);
    }
    if (expression instanceof Has) {
      return (expression as Has).path.parts[0] === 'payload';
    }
    return false;
  }

  private validateEffectPolicyTypes(): void {
    const command = this.program.deal.classes.get('EffectCommand');
    if ((this.program.effectPolicies.size > 0 || this.program.effectFailures.size > 0)
        && command === undefined) {
      throw new UiDiagnostic('UI2042', 'EffectCommand must be declared by the application',
        this.program.dealSource, 1, 1);
    }
    if (command === undefined) {
      return;
    }
    const expected = [['operation', 'string'], ['key', 'string'], ['delayMillis', 'number'],
      ['cancellationMode', 'string']];
    for (let i = 0; i < expected.length; i++) {
      const field = command.fields.get(expected[i][0]);
      if (field === undefined || field.type.name !== expected[i][1]
          || field.type.optional || field.type.array()) {
        throw new UiDiagnostic('UI2043', 'EffectCommand requires ' + expected[i][0] + ': '
          + expected[i][1], this.program.dealSource, 1, 1);
      }
    }
  }

  private qualifiedType(type: TypeRef, app: string): string {
    let name = type.name;
    if (name.indexOf('.') < 0 && this.program.deal.classes.has(name)) {
      name = 'app.' + name;
    }
    return name + UiDealGenerator.repeat('[]', type.dimensions)
      + (type.optional ? ' | null' : '');
  }

  private dealType(type: TypeRef): string {
    return type.name + UiDealGenerator.repeat('[]', type.dimensions)
      + (type.optional ? ' | null' : '');
  }

  static moduleName(path: string): string {
    const idx = path.lastIndexOf('/');
    const name = idx < 0 ? path : path.substring(idx + 1);
    return name.substring(0, name.length - '.deal'.length);
  }

  static simple(name: string): string {
    const dot = name.lastIndexOf('.');
    return dot < 0 ? name : name.substring(dot + 1);
  }

  static quote(value: string): string {
    // Canonical JSON string spellings are valid DEAL string literals and retain
    // the decoded UTF-16 units (including lone surrogates) on reparse.
    return CanonicalJson.serializeText(CanonicalJson.str(value));
  }

  static doubleText(value: number): string {
    if (Number.isInteger(value)) {
      return value + '.0';
    }
    return String(value);
  }

  static repeat(text: string, count: number): string {
    let result = '';
    for (let i = 0; i < count; i++) {
      result += text;
    }
    return result;
  }
}
