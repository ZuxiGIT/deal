// UiChecker — port of deal.ui.UiChecker: the Deal UI checking pass
// (deal-module extraction, view lowering, contracts, handlers).

import {
  UiSpan, UiImport, TypeRef, UiParameter, Expr, Literal, PathExpr, Unary, Binary,
  Has, Action, Node, Call, When, ForEach, View, ViewModule, UiField, PackClass,
  Contract, ChildrenContract, ParentContract, EventContract, AccessibilityContract,
  TokenPropContract, CapabilityContract, Component, Token, PackModule, DealClass,
  Handler, DealFunction, DealModule, RenderNode, RenderCall, RenderWhen, RenderForEach,
  RenderScope, CheckedMetadata, CheckedProgram
} from './model';
import { UiDiagnostic } from './diagnostic';
import { UiBorrowedValueChecker } from './borrow-checker';
import { DamagedUiNode } from './parser';
import { InspectionDiagnostics } from './inspection-diagnostics';
import { inspectDealSyntax } from './inspect-deal-syntax';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { TypeChecker } from '../checker/type-checker';
import { DealType, TypeArray, TypeBoolean, TypeClass, TypeNullable, TypeNull } from '../types/types';
import { UiCheckedExpressionResult, UiExpressionGuard, UiViewFlow, uiExpressionText } from './checked-expression';
import { Lexer } from '../lexer/lexer';
import { Parser } from '../parser/parser';
import {
  ProgramNode, StatementNode, ClassDeclaration, ClassField, FunctionDeclaration,
  ExportDeclaration, NamedType, QualifiedType, ArrayTypeNode, NullableType, TypeNode,
  Block, ReturnStatement, IfStatement, ElseIfBranch, ElseBlockBranch, ObjectLiteralExpr,
  Property, LiteralExpr, LiteralValue, StringLiteral
} from '../ast/nodes';

class InspectionBlocked extends Error {}

export class UiChecker {
  private collectedDiagnostics: InspectionDiagnostics | null = null;
  private unavailableTypes: Set<string> = new Set<string>();
  private unavailableViews: Set<string> = new Set<string>();
  private readonly typedEvents: boolean;
  private readonly flow: UiViewFlow | null;

  constructor(typedEvents: boolean = false, flow: UiViewFlow | null = null) {
    this.typedEvents = typedEvents;
    this.flow = flow;
  }

  diagnose(viewFile: string, viewModule: ViewModule, dealFile: string,
           deal: DealModule, packs: Map<string, PackModule>,
           diagnostics: InspectionDiagnostics, partial: boolean = false): void {
    if (this.collectedDiagnostics !== null) {
      throw new Error('Nested diagnostic collection');
    }
    if (partial) {
      const aliases = UiChecker.aliases(viewModule.imports);
      for (let i: number = 0; i < viewModule.views.length; i++) {
        const view = viewModule.views[i];
        if (view.root && view.parameters.length === 1) {
          const stateType = this.localType(view.parameters[0].type.name,
            aliases, dealFile, deal);
          if (!deal.classes.has(stateType) || this.unavailableTypes.has(stateType)) {
            return;
          }
        }
      }
    }
    this.unavailableViews.clear();
    this.collectedDiagnostics = diagnostics;
    try {
      try {
        this.checkAllow(viewFile, viewModule, dealFile, deal, packs, partial);
      } catch (error) {
        if (error instanceof InspectionBlocked) {
          return;
        }
        if (!(error instanceof UiDiagnostic)) {
          throw error as Error;
        }
        diagnostics.ui(error);
      }
    } finally {
      this.collectedDiagnostics = null;
    }
  }

  check(viewFile: string, viewModule: ViewModule, dealFile: string,
        deal: DealModule, packs: Map<string, PackModule>): CheckedProgram {
    return this.checkAllow(viewFile, viewModule, dealFile, deal, packs, false);
  }

  checkAllow(viewFile: string, viewModule: ViewModule, dealFile: string,
             deal: DealModule, packs: Map<string, PackModule>,
                           allowUnreachableUpdates: boolean): CheckedProgram {
    let incompleteInspection = this.collectedDiagnostics !== null && allowUnreachableUpdates;
    const aliases = UiChecker.aliases(viewModule.imports);
    let root: View | null = null;
    const views = new Map<string, View>();
    for (let i = 0; i < viewModule.views.length; i++) {
      const view = viewModule.views[i];
      if (this.collectedDiagnostics === null || !UiChecker.damagedNodes(view.nodes)) {
        try {
          UiChecker.requireSingleRoot(view.nodes, view.span);
        } catch (error) {
          const collected = this.collectedDiagnostics;
          if (collected === null || !(error instanceof UiDiagnostic)) {
            throw error as Error;
          }
          collected.ui(error);
          this.unavailableViews.add(view.name);
        }
      }
      if (views.has(view.name)) {
        this.error('UI2001', 'Duplicate view \'' + view.name + '\'', view.span);
      }
      views.set(view.name, view);
      if (view.root) {
        if (!view.exported || root !== null) {
          this.error('UI2002', 'Exactly one exported @ui-root view is required', view.span);
        }
        root = view;
      }
    }
    if (root === null) {
      throw new UiDiagnostic('UI2002', 'Exactly one exported @ui-root view is required',
        viewFile, 1, 1);
    }
    if (root.parameters.length !== 1) {
      this.error('UI2003', 'Root view requires one state parameter', root.span);
    }
    const rootRef = root as View;
    const stateType = this.localType(rootRef.parameters[0].type.name, aliases, dealFile,
      deal);
    const state = deal.classes.get(stateType);
    if (state === undefined) {
      this.error('UI2004', 'Unknown root state class \'' + stateType + '\'', rootRef.span);
    }
    const components = new Map<string, Component>();
    const packClasses = new Map<string, PackClass>();
    const tokens = new Map<string, Token>();
    for (let i = 0; i < viewModule.imports.length; i++) {
      const imported = viewModule.imports[i];
      const pack = packs.get(imported.specifier);
      if (pack === undefined) {
        continue;
      }
      pack.components.forEach((value: Component, name: string) => {
        components.set(imported.alias + '.' + name, value);
      });
      pack.classes.forEach((value: PackClass, name: string) => {
        packClasses.set(imported.alias + '.' + name, value);
      });
      pack.tokens.forEach((value: Token, name: string) => {
        tokens.set(imported.alias + '.' + name, value);
      });
    }
    this.validatePack(components, packClasses, tokens);
    const updates = UiChecker.handlers(deal.handlers, 'ui-update', this);
    const effects = UiChecker.handlers(deal.handlers, 'ui-effect', this);
    const effectPolicies = UiChecker.handlers(deal.handlers, 'ui-effect-policy', this);
    const effectFailures = UiChecker.handlers(deal.handlers, 'ui-effect-failure', this);
    const reachableActions = new Set<string>();
    const scope = new Map<string, TypeRef>();
    scope.set(rootRef.parameters[0].name, new TypeRef(stateType, false, false));
    if (this.collectedDiagnostics !== null && this.unavailableViews.has(rootRef.name)) {
      throw new InspectionBlocked();
    }
    if (this.flow !== null) {
      if (views.size !== 1) this.error('UI2053', 'Structured renderer props require a single state view', rootRef.span);
      this.flow.bind(rootRef.parameters[0].name, stateType);
    }
    const nodes = this.lower(rootRef.nodes, rootRef.name, scope, views, components,
      packClasses, tokens, deal, aliases, reachableActions, new Set<string>(), effects);
    this.validateParentContracts(nodes, null, components);
    if (this.collectedDiagnostics !== null
        && this.collectedDiagnostics.diagnostics.length > 0) {
      incompleteInspection = true;
    }
    reachableActions.forEach((action: string) => {
      if (!incompleteInspection && !updates.has(action)) {
        this.error('UI2005', 'Reachable action \'' + action
          + '\' requires exactly one @ui-update', rootRef.span);
      }
    });
    const completionActions = new Set<string>();
    UiChecker.effectCompletion(effects).forEach((name: string) => {
      completionActions.add(name);
    });
    UiChecker.effectCompletion(effectFailures).forEach((name: string) => {
      completionActions.add(name);
    });
    const unreachableActions: string[] = [];
    updates.forEach((handler: Handler, action: string) => {
      if (!allowUnreachableUpdates && !incompleteInspection && !reachableActions.has(action)
          && !completionActions.has(action)) {
        unreachableActions.push(action);
      }
    });
    if (unreachableActions.length > 0) {
      const span = (updates.get(unreachableActions[0]) as Handler).span;
      throw new UiDiagnostic('UI2006', 'Update actions are unreachable: '
        + unreachableActions.join(', '), span.file, span.line, span.column,
        'Bind every listed action to a compatible component event in the checked '
          + 'view graph', unreachableActions.join(', '));
    }
    effects.forEach((effect: Handler, key: string) => {
      if (!incompleteInspection && !updates.has(key)) {
        this.error('UI2007', 'Effect action requires an update', effect.span);
      }
      if (!incompleteInspection && !updates.has(effect.returnType)) {
        this.error('UI2008', 'Effect completion action requires an update', effect.span);
      }
      const policy = effectPolicies.get(key);
      if (policy !== undefined && policy.returnType !== 'EffectCommand') {
        this.error('UI2038', 'Effect policy must return EffectCommand', policy.span);
      }
      if (policy !== undefined && policy.stateType !== stateType) {
        this.error('UI2045', 'Effect policy state must match root state', policy.span);
      }
      const failure = effectFailures.get(key);
      if (!incompleteInspection && failure !== undefined
          && !updates.has(failure.returnType)) {
        this.error('UI2039', 'Effect failure mapper must return an update action',
          failure.span);
      }
      if (failure !== undefined && failure.stateType !== stateType) {
        this.error('UI2046', 'Effect failure mapper state must match root state',
          failure.span);
      }
    });
    effectPolicies.forEach((policy: Handler) => {
      if (policy.returnType !== 'EffectCommand') {
        this.error('UI2038', 'Effect policy must return EffectCommand', policy.span);
      }
      if (policy.stateType !== stateType) {
        this.error('UI2045', 'Effect policy state must match root state', policy.span);
      }
      if (!incompleteInspection && policy.mayStartEffect
          && !effects.has(policy.actionType)) {
        this.error('UI2040', 'Starting effect policy requires an effect', policy.span);
      }
    });
    effectFailures.forEach((failure: Handler, key: string) => {
      if (!incompleteInspection && !effects.has(key)) {
        this.error('UI2041', 'Effect failure mapper requires an effect', failure.span);
      }
    });
    const usedComponents = new Set<string>();
    UiChecker.collectComponents(nodes, usedComponents);
    const capabilities = new Map<string, string>();
    usedComponents.forEach((name: string) => {
      const component = components.get(name);
      if (component === undefined) {
        return;
      }
      for (let i = 0; i < component.contracts.length; i++) {
        const contract = component.contracts[i];
        if (contract instanceof CapabilityContract) {
          capabilities.set(name, (contract as CapabilityContract).name);
        }
      }
    });
    const packVersions = new Map<string, string>();
    const packDigests = new Map<string, string>();
    packs.forEach((pack: PackModule, specifier: string) => {
      packVersions.set(specifier, pack.version);
      packDigests.set(specifier, pack.digest);
    });
    const metadata = new CheckedMetadata(stateType,
      UiChecker.sortedSet(reachableActions), UiChecker.sortedSet(completionActions),
      UiChecker.sortedSet(usedComponents), capabilities, packVersions, packDigests);
    return new CheckedProgram(viewFile, dealFile, rootRef.name, stateType, views,
      components, packClasses, tokens, deal, nodes, updates, effects, effectPolicies,
      effectFailures, metadata);
  }

  // The deal module extraction over the ArkTS parser's AST (the ui-directives
  // are masked before the parse, exactly like DealUiDealSource.parserSource).
  parseDeal(file: string, source: string): DealModule {
    const masked = UiChecker.parserSource(source);
    const lexer = new Lexer(masked, file);
    const lexResult = lexer.tokenize();
    UiChecker.first(lexResult.diagnostics);
    const parser = new Parser(lexResult.tokens, file, lexResult.directiveEvents);
    const parseResult = parser.parse();
    UiChecker.first(parseResult.diagnostics);
    return this.dealModule(parseResult.program, file, source);
  }

  inspectDeal(file: string, source: string,
              diagnostics: InspectionDiagnostics): DealModule | null {
    const syntax = inspectDealSyntax(file, UiChecker.parserSource(source), diagnostics);
    this.unavailableTypes = syntax.damagedClasses;
    this.collectedDiagnostics = diagnostics;
    try {
      return this.dealModule(syntax.program, file, source, syntax.damaged);
    } finally {
      this.collectedDiagnostics = null;
    }
  }

  private dealModule(program: ProgramNode, file: string, source: string,
                     damaged: boolean = false): DealModule {
    const classes = new Map<string, DealClass>();
    const functionInfos = new Map<string, DealFunction>();
    const handlers: Handler[] = [];
    const functions: FunctionDeclaration[] = [];
    const declaredClasses = new Map<string, ClassDeclaration>();
    const declaredFunctions = new Map<string, FunctionDeclaration>();
    const exported = new Set<string>();
    for (let i = 0; i < program.statements.length; i++) {
      const statement = program.statements[i];
      const isExported = statement instanceof ExportDeclaration;
      const declaration = isExported ? (statement as ExportDeclaration).declaration
        : statement;
      if (declaration instanceof ClassDeclaration) {
        const clazz = declaration as ClassDeclaration;
        const fields = new Map<string, UiField>();
        for (let j = 0; j < clazz.fields.length; j++) {
          const field = clazz.fields[j];
          fields.set(field.name, new UiField(field.name, this.type(field.type,
            field.optional), null,
            new UiSpan(file, field.span.startLine, field.span.startColumn)));
        }
        classes.set(clazz.name, new DealClass(clazz.name, fields, isExported));
        declaredClasses.set(clazz.name, clazz);
      } else if (declaration instanceof FunctionDeclaration) {
        const fn = declaration as FunctionDeclaration;
        functions.push(fn);
        declaredFunctions.set(fn.name, fn);
        if (isExported) {
          exported.add(fn.name);
        }
      }
    }
    for (let i = 0; i < functions.length; i++) {
      const fn = functions[i];
      const parameters: TypeRef[] = [];
      for (let j = 0; j < fn.params.length; j++) {
        parameters.push(this.type(fn.params[j].type!, false));
      }
      functionInfos.set(fn.name, new DealFunction(fn.name, parameters,
        this.type(fn.returnType, false), exported.has(fn.name), fn.isAsync,
        new UiSpan(file, fn.span.startLine, fn.span.startColumn)));
    }
    for (let i = 0; i < functions.length; i++) {
      const fn = functions[i];
      try {
      const directive = UiChecker.directiveBefore(source, fn.span.startLine);
      if (directive === null) {
        continue;
      }
      const failure = directive === 'ui-effect-failure';
      const parameterCount = failure ? 3 : 2;
      if (!exported.has(fn.name) || fn.params.length !== parameterCount) {
        throw new UiDiagnostic('UI2034', failure
          ? 'Effect failure mapper must be exported with state, action, and message parameters'
          : 'UI handler must be exported with two parameters', file, fn.span.startLine,
          fn.span.startColumn);
      }
      const effect = directive === 'ui-effect';
      const policy = directive === 'ui-effect-policy' || failure;
      if (fn.isAsync !== effect) {
        throw new UiDiagnostic('UI2035', effect
          ? 'Effect must be async'
          : 'Update and effect policy must be synchronous', file, fn.span.startLine,
          fn.span.startColumn);
      }
      const state = UiChecker.typeName(fn.params[0].type!);
      const action = UiChecker.typeName(fn.params[1].type!);
      const returned = UiChecker.typeName(fn.returnType);
      if (failure && UiChecker.typeName(fn.params[2].type!) !== 'string') {
        throw new UiDiagnostic('UI2044',
          'Effect failure mapper message parameter must be string', file,
          fn.span.startLine, fn.span.startColumn);
      }
      if (!effect && !policy && state !== returned) {
        throw new UiDiagnostic('UI2036', 'Update must return root state', file,
          fn.span.startLine, fn.span.startColumn);
      }
      handlers.push(new Handler(fn.name, state, action, returned, directive,
        directive === 'ui-effect-policy' && this.policyMayStart(fn.body),
        new UiSpan(file, fn.span.startLine, fn.span.startColumn)));
      } catch (error) {
        const collected = this.collectedDiagnostics;
        if (collected === null || !(error instanceof UiDiagnostic)) {
          throw error as Error;
        }
        collected.ui(error);
      }
    }
    const handlerNames = new Set<string>();
    for (let i = 0; i < handlers.length; i++) {
      handlerNames.add(handlers[i].name);
    }
    if (!damaged) {
      try {
        new UiBorrowedValueChecker(file, declaredClasses, declaredFunctions)
          .check(handlerNames);
      } catch (error) {
        const collected = this.collectedDiagnostics;
        if (collected === null || !(error instanceof UiDiagnostic)) {
          throw error as Error;
        }
        collected.ui(error);
      }
    }
    return new DealModule(classes, functionInfos, handlers, file);
  }

  private policyMayStart(block: Block): boolean {
    for (let i = 0; i < block.statements.length; i++) {
      const statement = block.statements[i];
      if (statement instanceof ReturnStatement) {
        const returned = statement as ReturnStatement;
        if (returned.expr !== null && returned.expr instanceof ObjectLiteralExpr) {
          const object = returned.expr as ObjectLiteralExpr;
          for (let j = 0; j < object.properties.length; j++) {
            const property = object.properties[j];
            if (property.name === 'operation' && property.value instanceof LiteralExpr
                && (property.value as LiteralExpr).value instanceof StringLiteral
                && ((property.value as LiteralExpr).value as StringLiteral).value
                  === 'start') {
              return true;
            }
          }
        }
      }
      if (statement instanceof IfStatement
          && this.conditionalMayStart(statement as IfStatement)) {
        return true;
      }
    }
    return false;
  }

  private conditionalMayStart(conditional: IfStatement): boolean {
    if (this.policyMayStart(conditional.thenBlock)) {
      return true;
    }
    if (conditional.elseBranch === null) {
      return false;
    }
    const branch = conditional.elseBranch;
    if (branch instanceof ElseIfBranch) {
      return this.conditionalMayStart((branch as ElseIfBranch).value);
    }
    return this.policyMayStart((branch as ElseBlockBranch).value);
  }

  static parserSource(source: string): string {
    return source.replace(/^(\s*)\/\/ @(ui-(?:update|effect|effect-policy|effect-failure))(\s*)$/gm,
      '$1//  $2$3');
  }

  private static directiveBefore(source: string, declarationLine: number): string | null {
    const lines = source.split(/\r\n|[\n\u000b\f\r\u0085\u2028\u2029]/);
    for (let line = declarationLine - 2; line >= 0; line--) {
      const value = lines[line].trim();
      if (value.length === 0) {
        continue;
      }
      if (value === '// @ui-update') {
        return 'ui-update';
      }
      if (value === '// @ui-effect') {
        return 'ui-effect';
      }
      if (value === '// @ui-effect-policy') {
        return 'ui-effect-policy';
      }
      if (value === '// @ui-effect-failure') {
        return 'ui-effect-failure';
      }
      return null;
    }
    return null;
  }

  private type(type: TypeNode, optional: boolean): TypeRef {
    if (type instanceof NullableType) {
      return this.type((type as NullableType).innerType, true);
    }
    if (type instanceof ArrayTypeNode) {
      const element = this.type((type as ArrayTypeNode).elementType, optional);
      return TypeRef.of(element.name, element.optional, element.dimensions + 1);
    }
    return TypeRef.of(UiChecker.typeName(type), optional, 0);
  }

  static typeName(type: TypeNode): string {
    if (type instanceof NamedType) {
      return (type as NamedType).name;
    }
    if (type instanceof QualifiedType) {
      return (type as QualifiedType).moduleName + '.' + (type as QualifiedType).typeName;
    }
    if (type instanceof ArrayTypeNode) {
      return UiChecker.typeName((type as ArrayTypeNode).elementType) + '[]';
    }
    return type.toString();
  }

  private static first(diagnostics: CompilerDiagnostic[]): void {
    for (let i = 0; i < diagnostics.length; i++) {
      const diagnostic = diagnostics[i];
      if (diagnostic.severity === 'error') {
        throw new UiDiagnostic(diagnostic.code, diagnostic.message,
          diagnostic.range.file, diagnostic.range.startLine,
          diagnostic.range.startColumn, '', '', diagnostic.range.endLine,
          diagnostic.range.endColumn);
      }
    }
  }

  private lower(source: Node[], identity: string, scope: Map<string, TypeRef>,
                views: Map<string, View>, components: Map<string, Component>,
                packClasses: Map<string, PackClass>, tokens: Map<string, Token>,
                deal: DealModule, aliases: Map<string, string>,
                actions: Set<string>, viewStack: Set<string>,
                effects: Map<string, Handler>, guards: UiExpressionGuard[] = []): RenderNode[] {
    const result: RenderNode[] = [];
    let index = 0;
    for (let i = 0; i < source.length; i++) {
      const node = source[i];
      const nodeIdentity = identity + '/' + index++;
      if (node instanceof DamagedUiNode) {
        continue;
      }
      const stackBefore = new Set<string>(viewStack);
      try {
      if (node instanceof Call) {
        const call = node as Call;
        const view = views.get(UiChecker.simple(call.name));
        if (view !== undefined && !components.has(call.name)) {
          if (this.flow !== null) this.error('UI2053', 'Structured renderer props do not support loops or calls to other views', call.span);
          if (this.collectedDiagnostics !== null && this.unavailableViews.has(view.name)) {
            throw new InspectionBlocked();
          }
          if (call.children.length > 0) {
            this.error('UI2010', 'View calls reject children', call.span);
          }
          this.exactArguments(call.arguments_, view.parameters.map(
            (p: UiParameter) => p.name), call.span);
          if (viewStack.has(view.name)) {
            this.error('UI2011', 'Recursive view call \'' + view.name + '\'', call.span);
          }
          viewStack.add(view.name);
          const nested = new Map<string, TypeRef>();
          const bindings = new Map<string, Expr>();
          for (let j = 0; j < view.parameters.length; j++) {
            const parameter = view.parameters[j];
            const argument = call.arguments_.get(parameter.name);
            if (argument === undefined) {
              this.error('UI2030', 'Arguments must exactly match declared names', call.span);
            }
            this.checkAssignable(this.typeOf(argument as Expr, scope, deal, packClasses,
              tokens, aliases, actions, null), parameter.type, call.span);
            nested.set(parameter.name, parameter.type);
            bindings.set(parameter.name, argument as Expr);
          }
          result.push(new RenderScope(bindings, this.lower(view.nodes,
            nodeIdentity + '/' + view.name, nested, views, components, packClasses,
            tokens, deal, aliases, actions, viewStack, effects)));
          viewStack.delete(view.name);
          continue;
        }
        const component = components.get(call.name);
        if (component === undefined) {
          this.error('UI2012', 'Unknown component or view \'' + call.name + '\'',
            call.span);
        }
        const componentRef = component as Component;
        const props = this.findPackClass(componentRef.propsType, call.name, packClasses);
        const propertyErrors = this.exactProps(call.arguments_, props, call.span);
        if (propertyErrors.length > 0) {
          const collected = this.collectedDiagnostics;
          if (collected === null) {
            throw propertyErrors[0];
          }
          for (let j: number = 0; j < propertyErrors.length; j++) {
            collected.ui(propertyErrors[j]);
          }
        }
        const unavailableProps = new Set<string>();
        const events = new Map<string, EventContract>();
        let children = false;
        for (let j = 0; j < componentRef.contracts.length; j++) {
          const contract = componentRef.contracts[j];
          if (contract instanceof ChildrenContract) {
            const childPolicy = contract as ChildrenContract;
            children = true;
            if (childPolicy.required && call.children.length === 0) {
              this.error('UI2013', 'Component requires children', call.span);
            }
          }
          if (contract instanceof EventContract) {
            const event = contract as EventContract;
            events.set(event.prop, event);
            let eventField: UiField | null = null;
            for (let k = 0; k < props.fields.length; k++) {
              if (props.fields[k].name === event.prop) {
                eventField = props.fields[k];
              }
            }
            if (eventField === null) {
              this.error('UI2013', 'Event prop must have Action type', call.span);
            }
            if ((eventField as UiField).type.name !== 'Action') {
              this.error('UI2013', 'Event prop must have Action type', call.span);
            }
          }
          const contractProp = contract instanceof AccessibilityContract
            ? contract.prop : contract instanceof TokenPropContract ? contract.prop : null;
          if (contractProp !== null && unavailableProps.has(contractProp)) {
            continue;
          }
          try {
          if (contract instanceof AccessibilityContract) {
            const accessibility = contract as AccessibilityContract;
            if (call.arguments_.has(accessibility.prop)) {
              this.requireType(this.valueType(call.arguments_.get(accessibility.prop) as Expr,
                scope, deal, packClasses, tokens, aliases, actions, null, guards), 'string',
                call.span);
            }
          }
          if (contract instanceof TokenPropContract) {
            const tokenProp = contract as TokenPropContract;
            if (call.arguments_.has(tokenProp.prop)) {
              const value = call.arguments_.get(tokenProp.prop) as Expr;
              const isTokenRef = value instanceof PathExpr
                && tokens.has((value as PathExpr).parts.join('.'));
              if (!isTokenRef) {
                let tokenType = '';
                for (let k = 0; k < props.fields.length; k++) {
                  if (props.fields[k].name === tokenProp.prop) {
                    tokenType = props.fields[k].type.name;
                  }
                }
                const available: string[] = [];
                tokens.forEach((token: Token, key: string) => {
                  if (token.type.name === tokenType) {
                    available.push(key);
                  }
                });
                available.sort();
                this.error('UI2013', 'Token property \'' + call.name + '.' + tokenProp.prop
                  + '\' requires a ' + tokenType
                  + ' token reference, not quoted text. Available references: '
                  + available.join(', '), value.span);
              }
            }
          }
          } catch (error) {
            const collected = this.collectedDiagnostics;
            if (collected === null
                || (!(error instanceof UiDiagnostic) && !(error instanceof InspectionBlocked))) {
              throw error as Error;
            }
            if (contractProp !== null) {
              unavailableProps.add(contractProp);
            }
            if (error instanceof UiDiagnostic) {
              collected.ui(error);
            }
          }
        }
        if (!children && call.children.length > 0) {
          this.error('UI2013', 'Component rejects children', call.span);
        }
        call.arguments_.forEach((argument: Expr, key: string) => {
          if (unavailableProps.has(key)) {
            return;
          }
          let field: UiField | null = null;
          for (let k = 0; k < props.fields.length; k++) {
            if (props.fields[k].name === key) {
              field = props.fields[k];
            }
          }
          if (field === null && this.collectedDiagnostics !== null) {
            return;
          }
          try {
          if (field === null) {
            this.error('UI2029', 'Unknown prop \'' + key + '\'', argument.span);
          }
          const event = events.get(key);
          this.checkAssignable(this.valueType(argument, scope, deal, packClasses, tokens,
            aliases, actions, event === undefined ? null : event, guards), (field as UiField).type,
            argument.span);
          if (event !== undefined && argument instanceof Action) {
            const boundAction = argument as Action;
            const actionName = UiChecker.simple(boundAction.name);
            if ((event.prop === 'onChange' || event.prop === 'onSelect')
                && effects.has(actionName)) {
              this.error('UI2053', 'Effect-carrying action \'' + actionName
                + '\' must be bound to an explicit button event (onClick/onRetry), '
                + 'not an input \'' + event.prop + '\'', boundAction.span);
            }
          }
          if (event !== undefined && event.payload !== null
              && this.hasHostCapability(componentRef)
              && argument instanceof Action
              && (argument as Action).fields.size > 0) {
            let consumes = false;
            (argument as Action).fields.forEach((value: Expr) => {
              if (this.containsPayload(value)) {
                consumes = true;
              }
            });
            if (!consumes) {
              throw new UiDiagnostic('UI2052',
                'Host event action fields must consume the event payload',
                argument.span.file, argument.span.line, argument.span.column,
                'At least one action field derived from payload or payload.<field>',
                'Host payload ignored by constant or state-only action fields');
            }
          }
          } catch (error) {
            const collected = this.collectedDiagnostics;
            if (collected === null
                || (!(error instanceof UiDiagnostic) && !(error instanceof InspectionBlocked))) {
              throw error as Error;
            }
            unavailableProps.add(key);
            if (error instanceof UiDiagnostic) {
              collected.ui(error);
            }
          }
        });
        const loweredChildren = this.lower(call.children, nodeIdentity, scope, views,
          components, packClasses, tokens, deal, aliases, actions, viewStack, effects, guards);
        let childPolicy: ChildrenContract | null = null;
        for (let j = 0; j < componentRef.contracts.length; j++) {
          if (componentRef.contracts[j] instanceof ChildrenContract) {
            childPolicy = componentRef.contracts[j] as ChildrenContract;
          }
        }
        if (childPolicy !== null && (childPolicy as ChildrenContract).typed()) {
          const expected = this.childTypes(childPolicy as ChildrenContract, call.name);
          this.validateTypedChildren(loweredChildren, expected, components, call.span);
        }
        result.push(new RenderCall(call.name, call.arguments_, loweredChildren,
          nodeIdentity, call.span));
      } else if (node instanceof When) {
        const when = node as When;
        const flow = this.flow;
        if (flow === null) {
          this.requireType(this.typeOf(when.condition, scope, deal, packClasses, tokens,
            aliases, actions, null), 'boolean', when.condition.span);
        } else {
          const type = this.checkedValue(when.condition, guards, scope, tokens);
          if (!(type instanceof TypeBoolean)) {
            this.booleanMismatch(TypeChecker.typeName(type), when.condition.span);
          }
        }
        const condition = flow === null ? '' : uiExpressionText(when.condition, true);
        const yes = flow === null ? guards : guards.concat(new UiExpressionGuard(condition, true));
        const no = flow === null ? guards : guards.concat(new UiExpressionGuard(condition, false));
        result.push(new RenderWhen(when.condition,
          this.lower(when.thenNodes, nodeIdentity + '/then', scope, views, components,
            packClasses, tokens, deal, aliases, actions, viewStack, effects, yes),
          this.lower(when.elseNodes, nodeIdentity + '/else', scope, views, components,
            packClasses, tokens, deal, aliases, actions, viewStack, effects, no),
          nodeIdentity, when.span));
      } else {
        const each = node as ForEach;
        if (this.flow !== null) this.error('UI2053', 'Structured renderer props do not support loops or calls to other views', each.span);
        const array = this.typeOf(each.source, scope, deal, packClasses, tokens,
          aliases, actions, null);
        if (!array.array() || !UiChecker.sameName(array.name, each.item.type.name)) {
          this.error('UI2014', 'ForEach source must be exact item array', each.span);
        }
        const nested = new Map<string, TypeRef>(scope);
        nested.set(each.item.name, each.item.type);
        const key = this.typeOf(each.key, nested, deal, packClasses, tokens, aliases,
          actions, null);
        if (key.name !== 'number' && key.name !== 'string') {
          throw new UiDiagnostic('UI2015',
            'ForEach key must be a stable number or string item field',
            each.key.span.file, each.key.span.line, each.key.span.column,
            'stable number|string item field', key.name);
        }
        if (each.key.parts[0] !== each.item.name) {
          this.error('UI2016', 'ForEach key must be item-rooted', each.key.span);
        }
        result.push(new RenderForEach(each.source, each.item, each.key,
          this.lower(each.children, nodeIdentity + '/item', nested, views, components,
            packClasses, tokens, deal, aliases, actions, viewStack, effects),
          nodeIdentity, each.span));
      }
      } catch (error) {
        const collected = this.collectedDiagnostics;
        if (collected !== null && error instanceof InspectionBlocked) {
          continue;
        }
        if (collected === null || !(error instanceof UiDiagnostic)) {
          throw error as Error;
        }
        collected.ui(error);
      } finally {
        viewStack.clear();
        stackBefore.forEach((name: string) => viewStack.add(name));
      }
    }
    return result.slice();
  }

  private booleanMismatch(actual: string, span: UiSpan): never {
    throw new UiDiagnostic('UI2032', 'Operand requires a nonnullable boolean (no implicit coercion): expected boolean, got ' + actual,
      span.file, span.line, span.column, 'boolean', actual, span.endLine, span.endColumn);
  }

  private validateFlowBindings(expression: Expr, guards: UiExpressionGuard[],
                               scope: Map<string, TypeRef>, tokens: Map<string, Token>): void {
    if (expression instanceof PathExpr) {
      if (tokens.has(expression.parts.join('.'))) {
        this.error('UI2053', 'Structured renderer props do not support pack token references', expression.span);
      }
      if (!scope.has(expression.parts[0])) this.error('UI2021', 'Unknown path root ' + expression.parts[0], expression.span);
    } else if (expression instanceof Has) {
      const fact = this.checkedFact(expression.path, guards, scope, tokens);
      if (fact.selectedFieldOptional !== true) {
        this.error('UI2017', 'has requires an optional final field', expression.span);
      }
    } else if (expression instanceof Unary) {
      this.validateFlowBindings(expression.operand, guards, scope, tokens);
    } else if (expression instanceof Binary) {
      this.validateFlowBindings(expression.left, guards, scope, tokens);
      this.validateFlowBindings(expression.right, guards, scope, tokens);
    } else if (expression instanceof Action) {
      this.booleanMismatch('Action', expression.span);
    }
  }

  private checkedValue(expression: Expr, guards: UiExpressionGuard[], scope: Map<string, TypeRef>,
                       tokens: Map<string, Token>): DealType {
    const type = this.checkedFact(expression, guards, scope, tokens).type;
    if (type === null) throw new Error('Missing checked expression type');
    return type;
  }

  private checkedFact(expression: Expr, guards: UiExpressionGuard[], scope: Map<string, TypeRef>,
                      tokens: Map<string, Token>): UiCheckedExpressionResult {
    this.validateFlowBindings(expression, guards, scope, tokens);
    const flow = this.flow;
    if (flow === null) throw new Error('Missing checked view flow');
    const fact = flow.check(expression, guards);
    if (fact.type === null) {
      const diagnostic = fact.diagnostics.find(d => d.severity === 'error');
      if (diagnostic === undefined) throw new Error('Missing checked expression diagnostic');
      let code = 'UI2053';
      switch (diagnostic.code) {
        case 'E3006': case 'E3010': code = 'UI2020'; break;
        case 'E3007': code = 'UI2032'; break;
        case 'E3003': code = diagnostic.facts.reason === 'access.unsupported-member' ? 'UI2023' : 'UI2022'; break;
        case 'E3004': code = 'UI2025'; break;
        case 'E2004': case 'E4002': code = 'UI2024'; break;
      }
      const at = expression.span;
      throw new UiDiagnostic(code, diagnostic.message, at.file, at.line, at.column,
        diagnostic.facts.expected, diagnostic.facts.actual, at.endLine, at.endColumn);
    }
    return fact;
  }

  private valueType(expression: Expr, scope: Map<string, TypeRef>, deal: DealModule,
                    packClasses: Map<string, PackClass>, tokens: Map<string, Token>,
                    aliases: Map<string, string>, actions: Set<string>, event: EventContract | null,
                    guards: UiExpressionGuard[]): TypeRef {
    if (this.flow === null || expression instanceof Action) {
      return this.typeOf(expression, scope, deal, packClasses, tokens, aliases, actions, event, guards);
    }
    // Outside branches preserve legacy UI contract checks, while recording the
    // exact core facts that the renderer will consume.
    if (guards.length === 0) {
      const type = this.typeOf(expression, scope, deal, packClasses, tokens, aliases, actions, event);
      this.validateFlowBindings(expression, guards, scope, tokens);
      this.flow.check(expression, guards);
      return type;
    }
    return UiChecker.projectType(this.checkedValue(expression, guards, scope, tokens));
  }

  private static projectType(type: DealType): TypeRef {
    if (type instanceof TypeNullable) {
      const inner = UiChecker.projectType(type.inner);
      return TypeRef.of(inner.name, true, inner.dimensions);
    }
    if (type instanceof TypeArray) {
      const inner = UiChecker.projectType(type.element);
      return TypeRef.of(inner.name, inner.optional, inner.dimensions + 1);
    }
    return new TypeRef(type instanceof TypeClass ? type.name : TypeChecker.typeName(type), type instanceof TypeNull, false);
  }

  private typeOf(expression: Expr, scope: Map<string, TypeRef>, deal: DealModule,
                 packClasses: Map<string, PackClass>, tokens: Map<string, Token>,
                 aliases: Map<string, string>, actions: Set<string>,
                 event: EventContract | null, guards: UiExpressionGuard[] = []): TypeRef {
    if (expression instanceof Literal) {
      const literal = expression as Literal;
      return new TypeRef(literal.type, literal.value === null, false);
    }
    if (expression instanceof PathExpr) {
      return this.pathType(expression as PathExpr, scope, deal, packClasses, tokens);
    }
    if (expression instanceof Has) {
      const operand = this.pathType((expression as Has).path, scope, deal, packClasses,
        tokens);
      if (!operand.optional) {
        this.error('UI2017', 'has requires an optional final field', expression.span);
      }
      return UiChecker.primitive('boolean');
    }
    if (expression instanceof Action) {
      const action = expression as Action;
      const name = UiChecker.simple(action.name);
      if (this.collectedDiagnostics !== null && this.unavailableTypes.has(name)) {
        throw new InspectionBlocked();
      }
      const declaration = deal.classes.get(name);
      if (declaration === undefined) {
        this.error('UI2018', 'Unknown nominal action \'' + name + '\'', action.span);
      }
      const declarationRef = declaration as DealClass;
      this.exactArguments(action.fields, Array.from(declarationRef.fields.keys()),
        action.span);
      const actionScope = new Map<string, TypeRef>(scope);
      if (event !== null && event.payload !== null) {
        actionScope.set('payload', event.payload);
      }
      // Checked renderer events use the exact event-entry scope, including
      // the guard facts at each action field occurrence.
      if (event !== null && (this.typedEvents || this.flow !== null)) {
        const flow = this.flow;
        if (flow !== null) {
          action.fields.forEach((value: Expr) => flow.bindActionField(value, guards));
        }
      } else {
        action.fields.forEach((value: Expr, field: string) => {
          this.checkAssignable(this.typeOf(value, actionScope, deal, packClasses, tokens,
            aliases, actions, null),
            (declarationRef.fields.get(field) as UiField).type, value.span);
        });
      }
      actions.add(name);
      return UiChecker.primitive('Action');
    }
    if (expression instanceof Unary) {
      const unary = expression as Unary;
      const operand = this.typeOf(unary.operand, scope, deal, packClasses, tokens,
        aliases, actions, event);
      this.requireType(operand, unary.operator === '!' ? 'boolean' : operand.name,
        unary.span);
      if (unary.operator === '-' && operand.name !== 'number') {
        this.error('UI2019', 'Unary - requires numeric operand', unary.span);
      }
      return operand;
    }
    const binary = expression as Binary;
    const left = this.typeOf(binary.left, scope, deal, packClasses, tokens, aliases,
      actions, event);
    const right = this.typeOf(binary.right, scope, deal, packClasses, tokens, aliases,
      actions, event);
    if (binary.operator === '&&' || binary.operator === '||') {
      this.requireType(left, 'boolean', binary.span);
      this.requireType(right, 'boolean', binary.span);
      return UiChecker.primitive('boolean');
    }
    if (binary.operator === '===' || binary.operator === '!=='
        || binary.operator === '<' || binary.operator === '<=' || binary.operator === '>'
        || binary.operator === '>=') {
      if (!UiChecker.sameName(left.name, right.name)) {
        this.typeMismatch(binary, left, right);
      }
      return UiChecker.primitive('boolean');
    }
    if (binary.operator === '+' || binary.operator === '-' || binary.operator === '*'
        || binary.operator === '/') {
      if (!UiChecker.sameName(left.name, right.name)) {
        this.typeMismatch(binary, left, right);
      }
      return left;
    }
    throw new Error(binary.operator);
  }

  private pathType(path: PathExpr, scope: Map<string, TypeRef>, deal: DealModule,
                   packClasses: Map<string, PackClass>, tokens: Map<string, Token>): TypeRef {
    const joined = path.parts.join('.');
    const token = tokens.get(joined);
    if (token !== undefined) {
      return token.type;
    }
    let current = scope.get(path.parts[0]);
    if (current === undefined) {
      const available: string[] = [];
      scope.forEach((value: TypeRef, key: string) => {
        available.push(key + ': ' + value.name);
      });
      available.sort();
      throw new UiDiagnostic('UI2021', 'Unknown path root \'' + path.parts[0]
        + '\'. Only bindings visible in this lexical scope may be used.',
        path.span.file, path.span.line, path.span.column, available.join(', '),
        path.parts[0]);
    }
    for (let i = 1; i < path.parts.length; i++) {
      const fieldName = path.parts[i];
      if (current.optional) {
        this.error('UI2022', 'Nullable intermediate path access', path.span);
      }
      if (current.array()) {
        throw new UiDiagnostic('UI2023', 'Arrays may be used only as the direct '
          + 'collection source of ForEach; expose count or presence as an explicit '
          + 'DEAL field', path.span.file, path.span.line, path.span.column,
          'direct ForEach collection path or explicit scalar field', joined);
      }
      if (this.collectedDiagnostics !== null
          && this.unavailableTypes.has(UiChecker.simple(current.name))) {
        throw new InspectionBlocked();
      }
      const clazz = deal.classes.get(UiChecker.simple(current.name));
      const packClass = clazz === undefined
        ? this.uniquePackClass(current.name, packClasses, path.span) : null;
      if (clazz === undefined && packClass === null) {
        throw new UiDiagnostic('UI2023', 'Path traverses a value that has no declared '
          + 'fields', path.span.file, path.span.line, path.span.column,
          'declared nominal field path', joined);
      }
      let field: UiField | null = null;
      if (clazz !== undefined) {
        const clazzRef = clazz as DealClass;
        const found = clazzRef.fields.get(fieldName);
        field = found === undefined ? null : found;
      } else {
        const packRef = packClass as PackClass;
        for (let j = 0; j < packRef.fields.length; j++) {
          if (packRef.fields[j].name === fieldName) {
            field = packRef.fields[j];
          }
        }
      }
      if (field === null) {
        const keys: string[] = [];
        if (clazz !== undefined) {
          const clazzRef = clazz as DealClass;
          clazzRef.fields.forEach((value: UiField, key: string) => {
            keys.push(key);
          });
        } else {
          const packRef = packClass as PackClass;
          for (let j = 0; j < packRef.fields.length; j++) {
            keys.push(packRef.fields[j].name);
          }
        }
        keys.sort();
        throw new UiDiagnostic('UI2024', 'Unknown field \'' + fieldName + '\'',
          path.span.file, path.span.line, path.span.column, keys.join(', '), fieldName);
      }
      current = (field as UiField).type;
    }
    return current;
  }

  private uniquePackClass(typeName: string, classes: Map<string, PackClass>,
                          span: UiSpan): PackClass | null {
    const matches: PackClass[] = [];
    classes.forEach((value: PackClass, key: string) => {
      if (key === typeName || UiChecker.simple(key) === UiChecker.simple(typeName)) {
        matches.push(value);
      }
    });
    if (matches.length > 1) {
      this.error('UI2023', 'Ambiguous pack class \'' + typeName + '\'', span);
    }
    return matches.length === 0 ? null : matches[0];
  }

  private validatePack(components: Map<string, Component>, classes: Map<string, PackClass>,
                       tokens: Map<string, Token>): void {
    components.forEach((component: Component, key: string) => {
      const props = this.findPackClass(component.propsType, key, classes);
      const fields = new Set<string>();
      for (let i = 0; i < props.fields.length; i++) {
        fields.add(props.fields[i].name);
      }
      for (let i = 0; i < component.contracts.length; i++) {
        const contract = component.contracts[i];
        let prop: string | null = null;
        if (contract instanceof EventContract) {
          prop = (contract as EventContract).prop;
        } else if (contract instanceof AccessibilityContract) {
          prop = (contract as AccessibilityContract).prop;
        } else if (contract instanceof TokenPropContract) {
          prop = (contract as TokenPropContract).prop;
        }
        if (prop !== null && !fields.has(prop)) {
          this.error('UI2025', 'Contract references unknown prop \'' + prop + '\'',
            component.span);
        }
        if (contract instanceof EventContract) {
          const event = contract as EventContract;
          let field: UiField | null = null;
          for (let j = 0; j < props.fields.length; j++) {
            if (props.fields[j].name === event.prop) {
              field = props.fields[j];
            }
          }
          if (field === null || (field as UiField).type.name !== 'Action') {
            this.error('UI2025', 'Event prop must have Action type', component.span);
          }
        }
        if (contract instanceof ChildrenContract
            && (contract as ChildrenContract).typed()) {
          const expected = this.childTypes(contract as ChildrenContract, key);
          expected.forEach((name: string) => {
            if (!components.has(name)) {
              this.error('UI2047', 'Typed children reference unknown component \''
                + name + '\'', component.span);
            }
          });
        }
        if (contract instanceof ParentContract) {
          const expected = this.componentTypes((contract as ParentContract).componentType,
            key);
          expected.forEach((name: string) => {
            if (!components.has(name)) {
              this.error('UI2047', 'Parent contract references unknown component \''
                + name + '\'', component.span);
            }
          });
        }
      }
    });
    classes.forEach((clazz: PackClass) => {
      for (let i = 0; i < clazz.fields.length; i++) {
        const field = clazz.fields[i];
        if (field.defaultValue instanceof PathExpr
            && !tokens.has((field.defaultValue as PathExpr).parts.join('.'))) {
          this.error('UI2026', 'Pack-default name must resolve to token', field.span);
        }
      }
    });
    tokens.forEach((token: Token) => {
      if (token.value === null) {
        this.error('UI2026', 'Token requires a host value', token.span);
      }
    });
  }

  private findPackClass(name: string, component: string,
                        classes: Map<string, PackClass>): PackClass {
    const key = name.indexOf('.') >= 0 ? name : UiChecker.prefix(component) + name;
    const result = classes.get(key);
    if (result === undefined) {
      throw new UiDiagnostic('UI2027', 'Unknown prop class \'' + name + '\'', '<pack>',
        1, 1);
    }
    return result;
  }

  private qualifyComponent(name: string, parent: string): string {
    return name.indexOf('.') >= 0 ? name : UiChecker.prefix(parent) + name;
  }

  private childTypes(policy: ChildrenContract, parent: string): Set<string> {
    return this.componentTypes(policy.componentType as string, parent);
  }

  private componentTypes(specification: string, relativeTo: string): Set<string> {
    const result = new Set<string>();
    const names = specification.split('|');
    for (let i = 0; i < names.length; i++) {
      result.add(this.qualifyComponent(names[i], relativeTo));
    }
    return result;
  }

  private validateParentContracts(nodes: RenderNode[], parent: string | null,
                                  components: Map<string, Component>): void {
    for (let i = 0; i < nodes.length; i++) {
      const node = nodes[i];
      if (node instanceof RenderCall) {
        const call = node as RenderCall;
        const component = components.get(call.name);
        if (component !== undefined) {
          let policy: ParentContract | null = null;
          for (let j = 0; j < component.contracts.length; j++) {
            if (component.contracts[j] instanceof ParentContract) {
              policy = component.contracts[j] as ParentContract;
            }
          }
          if (policy !== null) {
            const expected = this.componentTypes(
              (policy as ParentContract).componentType, call.name);
            if (parent === null || !expected.has(parent)) {
              const names: string[] = [];
              expected.forEach((name: string) => {
                names.push(name);
              });
              const diagnostic = new UiDiagnostic('UI2049',
                'Component is outside its compiler-declared parent contract',
                call.span.file, call.span.line, call.span.column, names.join(' | '),
                parent === null ? 'root' : parent);
              const collected = this.collectedDiagnostics;
              if (collected === null) {
                throw diagnostic;
              }
              collected.ui(diagnostic);
            }
          }
        }
        this.validateParentContracts(call.children, call.name, components);
      } else if (node instanceof RenderWhen) {
        const when = node as RenderWhen;
        this.validateParentContracts(when.thenNodes, parent, components);
        this.validateParentContracts(when.elseNodes, parent, components);
      } else if (node instanceof RenderForEach) {
        this.validateParentContracts((node as RenderForEach).children, parent,
          components);
      } else if (node instanceof RenderScope) {
        this.validateParentContracts((node as RenderScope).children, parent,
          components);
      }
    }
  }

  private validateTypedChildren(nodes: RenderNode[], expected: Set<string>,
                                components: Map<string, Component>,
                                parentSpan: UiSpan): void {
    expected.forEach((component: string) => {
      if (!components.has(component)) {
        this.error('UI2047', 'Unknown typed child component \'' + component + '\'',
          parentSpan);
      }
    });
    const expectedNames: string[] = [];
    expected.forEach((name: string) => {
      expectedNames.push(name);
    });
    const expectedDescription = expectedNames.join(' | ');
    for (let i = 0; i < nodes.length; i++) {
      const node = nodes[i];
      if (node instanceof RenderCall) {
        const call = node as RenderCall;
        if (!expected.has(call.name)) {
          throw new UiDiagnostic('UI2048',
            'Child violates the compiler-declared typed-child contract',
            call.span.file, call.span.line, call.span.column, expectedDescription,
            call.name);
        }
      } else if (node instanceof RenderWhen) {
        const when = node as RenderWhen;
        this.validateTypedChildren(when.thenNodes, expected, components, parentSpan);
        this.validateTypedChildren(when.elseNodes, expected, components, parentSpan);
      } else if (node instanceof RenderForEach) {
        this.validateTypedChildren((node as RenderForEach).children, expected,
          components, parentSpan);
      } else if (node instanceof RenderScope) {
        this.validateTypedChildren((node as RenderScope).children, expected,
          components, parentSpan);
      }
    }
  }

  private exactProps(values: Map<string, Expr>, props: PackClass,
                     span: UiSpan): UiDiagnostic[] {
    const diagnostics: UiDiagnostic[] = [];
    const known = new Set<string>();
    for (let i = 0; i < props.fields.length; i++) {
      const field = props.fields[i];
      known.add(field.name);
      if (!field.type.optional && field.defaultValue === null
          && !values.has(field.name)) {
        diagnostics.push(new UiDiagnostic('UI2028',
          'Missing required prop \'' + field.name + '\'', span.file, span.line,
          span.column, field.name + ': ' + field.type.name
            + (field.type.array() ? '[]' : ''), 'absent'));
      }
    }
    values.forEach((value: Expr, name: string) => {
      if (!known.has(name)) {
        const keys: string[] = [];
        known.forEach((key: string) => {
          keys.push(key);
        });
        keys.sort();
        diagnostics.push(new UiDiagnostic('UI2029', 'Unknown prop \'' + name + '\'',
          span.file, span.line, span.column, keys.join(', '), name));
      }
    });
    return diagnostics.slice();
  }

  private exactArguments(values: Map<string, Expr>, names: string[],
                         span: UiSpan): void {
    const valueKeys: string[] = [];
    values.forEach((value: Expr, key: string) => {
      valueKeys.push(key);
    });
    const nameSet = new Set<string>(names);
    if (valueKeys.length !== nameSet.size) {
      this.error('UI2030', 'Arguments must exactly match declared names', span);
      return;
    }
    for (let i = 0; i < valueKeys.length; i++) {
      if (!nameSet.has(valueKeys[i])) {
        this.error('UI2030', 'Arguments must exactly match declared names', span);
      }
    }
  }

  private hasHostCapability(component: Component): boolean {
    for (let i = 0; i < component.contracts.length; i++) {
      if (component.contracts[i] instanceof CapabilityContract
          && (component.contracts[i] as CapabilityContract).name.startsWith('host.')) {
        return true;
      }
    }
    return false;
  }

  private containsPayload(expression: Expr): boolean {
    if (expression instanceof PathExpr) {
      return (expression as PathExpr).parts.length > 0
        && (expression as PathExpr).parts[0] === 'payload';
    }
    if (expression instanceof Has) {
      return this.containsPayload((expression as Has).path);
    }
    if (expression instanceof Unary) {
      return this.containsPayload((expression as Unary).operand);
    }
    if (expression instanceof Binary) {
      return this.containsPayload((expression as Binary).left)
        || this.containsPayload((expression as Binary).right);
    }
    return false;
  }

  private checkAssignable(actual: TypeRef, expected: TypeRef, span: UiSpan): void {
    if (actual.name === 'null' && expected.optional) {
      return;
    }
    if (!UiChecker.sameName(actual.name, expected.name)
        || actual.array() !== expected.array()) {
      throw new UiDiagnostic('UI2031', 'Expected ' + expected.name + ', got '
        + actual.name, span.file, span.line, span.column,
        expected.name + (expected.array() ? '[]' : ''),
        actual.name + (actual.array() ? '[]' : ''));
    }
  }

  private requireType(actual: TypeRef, expected: string, span: UiSpan): void {
    if (expected === 'boolean' && (actual.array() || actual.optional)) {
      this.booleanMismatch(actual.name + (actual.array() ? '[]' : '') + (actual.optional ? ' | null' : ''), span);
    }
    if (actual.name !== expected) this.error('UI2032', 'Expected ' + expected, span);
  }

  private static primitive(name: string): TypeRef {
    return new TypeRef(name, false, false);
  }

  static sameName(left: string, right: string): boolean {
    return UiChecker.simple(left) === UiChecker.simple(right);
  }

  private static prefix(name: string): string {
    const dot = name.lastIndexOf('.');
    return dot < 0 ? '' : name.substring(0, dot + 1);
  }

  static simple(name: string): string {
    const dot = name.lastIndexOf('.');
    return dot < 0 ? name : name.substring(dot + 1);
  }

  static handlers(source: Handler[], kind: string, checker: UiChecker): Map<string, Handler> {
    const result = new Map<string, Handler>();
    const unavailable = new Set<string>();
    for (let i = 0; i < source.length; i++) {
      const handler = source[i];
      if (handler.kind !== kind) {
        continue;
      }
      if (result.has(handler.actionType) || unavailable.has(handler.actionType)) {
        const diagnostic = new UiDiagnostic('UI2033', 'Duplicate ' + kind
          + ' handler for action \'' + handler.actionType + '\'', handler.span.file,
          handler.span.line, handler.span.column);
        const collected = checker.collectedDiagnostics;
        if (collected === null) {
          throw diagnostic;
        }
        collected.ui(diagnostic);
        unavailable.add(handler.actionType);
        result.delete(handler.actionType);
        continue;
      }
      result.set(handler.actionType, handler);
    }
    return result;
  }

  static aliases(imports: UiImport[]): Map<string, string> {
    const result = new Map<string, string>();
    for (let i = 0; i < imports.length; i++) {
      result.set(imports[i].alias, imports[i].specifier);
    }
    return result;
  }

  private localType(name: string, aliases: Map<string, string>, dealFile: string,
                    deal: DealModule): string {
    if (name.indexOf('.') < 0) {
      return name;
    }
    const alias = name.substring(0, name.indexOf('.'));
    const specifier = aliases.get(alias);
    if (specifier === undefined) {
      return name;
    }
    let resolved = UiChecker.resolvePath(UiChecker.parentOf(dealFile), specifier);
    if (!resolved.endsWith('.deal')) {
      resolved = resolved + '.deal';
    }
    return resolved === UiChecker.normalizePath(deal.source) ? UiChecker.simple(name)
      : name;
  }

  private static parentOf(path: string): string {
    const trimmed = path.length > 0 && path.endsWith('/')
      ? path.substring(0, path.length - 1) : path;
    const idx = trimmed.lastIndexOf('/');
    return idx < 0 ? '' : trimmed.substring(0, idx);
  }

  private static resolvePath(base: string, relative: string): string {
    const parts = (base + '/' + relative).split('/');
    const stack: string[] = [];
    for (let i = 0; i < parts.length; i++) {
      if (parts[i] === '.' || parts[i] === '') {
        continue;
      }
      if (parts[i] === '..') {
        if (stack.length > 0) {
          stack.pop();
        }
        continue;
      }
      stack.push(parts[i]);
    }
    return stack.join('/');
  }

  private static normalizePath(path: string): string {
    return UiChecker.resolvePath('', path);
  }

  private static effectCompletion(effects: Map<string, Handler>): Set<string> {
    const result = new Set<string>();
    effects.forEach((handler: Handler) => {
      result.add(handler.returnType);
    });
    return result;
  }

  private static collectComponents(nodes: RenderNode[], result: Set<string>): void {
    for (let i = 0; i < nodes.length; i++) {
      const node = nodes[i];
      if (node instanceof RenderCall) {
        const call = node as RenderCall;
        result.add(call.name);
        UiChecker.collectComponents(call.children, result);
      } else if (node instanceof RenderWhen) {
        const when = node as RenderWhen;
        UiChecker.collectComponents(when.thenNodes, result);
        UiChecker.collectComponents(when.elseNodes, result);
      } else if (node instanceof RenderForEach) {
        UiChecker.collectComponents((node as RenderForEach).children, result);
      } else if (node instanceof RenderScope) {
        UiChecker.collectComponents((node as RenderScope).children, result);
      }
    }
  }

  private static damagedNodes(nodes: Node[]): boolean {
    for (let i: number = 0; i < nodes.length; i++) {
      const node = nodes[i];
      if (node instanceof DamagedUiNode) {
        return true;
      }
      if (node instanceof When
          && (UiChecker.damagedNodes(node.thenNodes)
            || UiChecker.damagedNodes(node.elseNodes))) {
        return true;
      }
      if ((node instanceof Call || node instanceof ForEach)
          && UiChecker.damagedNodes(node.children)) {
        return true;
      }
    }
    return false;
  }

  private static requireSingleRoot(nodes: Node[], span: UiSpan): void {
    for (let i: number = 0; i < nodes.length; i++) {
      if (nodes[i] instanceof DamagedUiNode) {
        return;
      }
    }
    if (nodes.length !== 1) {
      throw new UiDiagnostic('UI2037', 'View must produce exactly one root node',
        span.file, span.line, span.column, 'one root node',
        nodes.length + ' root nodes');
    }
    const root = nodes[0];
    if (root instanceof ForEach) {
      throw new UiDiagnostic('UI2037', 'View root cannot be repeated',
        root.span.file, root.span.line, root.span.column,
        'one non-repeated component root', 'ForEach root');
    }
    if (root instanceof When) {
      const when = root as When;
      UiChecker.requireSingleRoot(when.thenNodes, when.span);
      UiChecker.requireSingleRoot(when.elseNodes, when.span);
    }
  }

  private error(code: string, message: string, span: UiSpan): void {
    throw new UiDiagnostic(code, message, span.file, span.line, span.column);
  }

  private typeMismatch(binary: Binary, left: TypeRef, right: TypeRef): void {
    throw new UiDiagnostic('UI2020', 'Operator \'' + binary.operator
      + '\' requires matching operand types; Deal UI performs no implicit coercion',
      binary.span.file, binary.span.line, binary.span.column, left.name, right.name);
  }

  private static sortedSet(set: Set<string>): string[] {
    const values: string[] = [];
    set.forEach((value: string) => {
      values.push(value);
    });
    values.sort();
    return values;
  }
}
