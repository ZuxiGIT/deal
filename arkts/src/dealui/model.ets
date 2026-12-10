// UiModel — port of deal.ui.UiModel: the Deal UI frontend's model records.

export class UiSpan {
  readonly file: string;
  readonly line: number;
  readonly column: number;
  readonly endLine: number;
  readonly endColumn: number;

  constructor(file: string, line: number, column: number, endLine?: number,
              endColumn?: number) {
    this.file = file;
    this.line = line;
    this.column = column;
    this.endLine = endLine === undefined ? line : endLine;
    this.endColumn = endColumn === undefined ? column : endColumn;
  }
}

export class UiImport {
  readonly alias: string;
  readonly specifier: string;
  readonly span: UiSpan;

  constructor(alias: string, specifier: string, span: UiSpan) {
    this.alias = alias;
    this.specifier = specifier;
    this.span = span;
  }
}

export class TypeRef {
  readonly name: string;
  readonly optional: boolean;
  readonly dimensions: number;

  constructor(name: string, optional: boolean, array: boolean) {
    this.name = name;
    this.optional = optional;
    this.dimensions = array ? 1 : 0;
  }

  static of(name: string, optional: boolean, dimensions: number): TypeRef {
    return new TypeRef(name, optional, dimensions > 0);
  }

  array(): boolean {
    return this.dimensions > 0;
  }
}

export class UiParameter {
  readonly name: string;
  readonly type: TypeRef;

  constructor(name: string, type: TypeRef) {
    this.name = name;
    this.type = type;
  }
}

export abstract class Expr {
  readonly span: UiSpan;

  constructor(span: UiSpan) {
    this.span = span;
  }
}

export class Literal extends Expr {
  readonly value: Object | null;
  readonly type: string;

  constructor(value: Object | null, type: string, span: UiSpan) {
    super(span);
    this.value = value;
    this.type = type;
  }
}

export class PathExpr extends Expr {
  readonly parts: string[];

  constructor(parts: string[], span: UiSpan) {
    super(span);
    this.parts = parts.slice();
  }
}

export class Unary extends Expr {
  readonly operator: string;
  readonly operand: Expr;

  constructor(operator: string, operand: Expr, span: UiSpan) {
    super(span);
    this.operator = operator;
    this.operand = operand;
  }
}

export class Binary extends Expr {
  readonly operator: string;
  readonly left: Expr;
  readonly right: Expr;

  constructor(operator: string, left: Expr, right: Expr, span: UiSpan) {
    super(span);
    this.operator = operator;
    this.left = left;
    this.right = right;
  }
}

export class Has extends Expr {
  readonly path: PathExpr;

  constructor(path: PathExpr, span: UiSpan) {
    super(span);
    this.path = path;
  }
}

export class Action extends Expr {
  readonly name: string;
  readonly fields: Map<string, Expr>;

  constructor(name: string, fields: Map<string, Expr>, span: UiSpan) {
    super(span);
    this.name = name;
    this.fields = new Map<string, Expr>(fields);
  }
}

export abstract class Node {
  readonly span: UiSpan;

  constructor(span: UiSpan) {
    this.span = span;
  }
}

export class Call extends Node {
  readonly name: string;
  readonly arguments_: Map<string, Expr>;
  readonly children: Node[];
  readonly childBlock: UiSpan | null;

  constructor(name: string, args: Map<string, Expr>, children: Node[],
              childBlock: UiSpan | null, span: UiSpan) {
    super(span);
    this.name = name;
    this.arguments_ = new Map<string, Expr>(args);
    this.children = children.slice();
    this.childBlock = childBlock;
  }
}

export class When extends Node {
  readonly condition: Expr;
  readonly thenNodes: Node[];
  readonly elseNodes: Node[];

  constructor(condition: Expr, thenNodes: Node[], elseNodes: Node[], span: UiSpan) {
    super(span);
    this.condition = condition;
    this.thenNodes = thenNodes.slice();
    this.elseNodes = elseNodes.slice();
  }
}

export class ForEach extends Node {
  readonly source: PathExpr;
  readonly item: UiParameter;
  readonly key: PathExpr;
  readonly children: Node[];

  constructor(source: PathExpr, item: UiParameter, key: PathExpr, children: Node[],
              span: UiSpan) {
    super(span);
    this.source = source;
    this.item = item;
    this.key = key;
    this.children = children.slice();
  }
}

export class View {
  readonly exported: boolean;
  readonly root: boolean;
  readonly name: string;
  readonly parameters: UiParameter[];
  readonly nodes: Node[];
  readonly span: UiSpan;

  constructor(exported: boolean, root: boolean, name: string,
              parameters: UiParameter[], nodes: Node[], span: UiSpan) {
    this.exported = exported;
    this.root = root;
    this.name = name;
    this.parameters = parameters.slice();
    this.nodes = nodes.slice();
    this.span = span;
  }
}

export class ViewModule {
  readonly imports: UiImport[];
  readonly views: View[];
  readonly source: string;

  constructor(imports: UiImport[], views: View[], source: string) {
    this.imports = imports.slice();
    this.views = views.slice();
    this.source = source;
  }
}

export class UiField {
  readonly name: string;
  readonly type: TypeRef;
  readonly defaultValue: Expr | null;
  readonly span: UiSpan;

  constructor(name: string, type: TypeRef, defaultValue: Expr | null, span: UiSpan) {
    this.name = name;
    this.type = type;
    this.defaultValue = defaultValue;
    this.span = span;
  }
}

export class PackClass {
  readonly name: string;
  readonly fields: UiField[];
  readonly span: UiSpan;

  constructor(name: string, fields: UiField[], span: UiSpan) {
    this.name = name;
    this.fields = fields.slice();
    this.span = span;
  }
}

export abstract class Contract {
}

export class ChildrenContract extends Contract {
  readonly required: boolean;
  readonly componentType: string | null;

  constructor(required: boolean, componentType: string | null) {
    super();
    this.required = required;
    this.componentType = componentType;
  }

  typed(): boolean {
    return this.componentType !== null;
  }
}

export class ParentContract extends Contract {
  readonly componentType: string;

  constructor(componentType: string) {
    super();
    this.componentType = componentType;
  }
}

export class EventContract extends Contract {
  readonly prop: string;
  readonly payload: TypeRef | null;
  // Authored type text from the first through the last annotation token.
  readonly payloadAnnotation: string | null;

  constructor(prop: string, payload: TypeRef | null, payloadAnnotation: string | null = null) {
    super();
    this.prop = prop;
    this.payload = payload;
    this.payloadAnnotation = payloadAnnotation;
  }
}

export class AccessibilityContract extends Contract {
  readonly prop: string;

  constructor(prop: string) {
    super();
    this.prop = prop;
  }
}

export class TokenPropContract extends Contract {
  readonly prop: string;

  constructor(prop: string) {
    super();
    this.prop = prop;
  }
}

export class CapabilityContract extends Contract {
  readonly name: string;

  constructor(name: string) {
    super();
    this.name = name;
  }
}

export class Component {
  readonly name: string;
  readonly propsType: string;
  readonly contracts: Contract[];
  readonly span: UiSpan;

  constructor(name: string, propsType: string, contracts: Contract[], span: UiSpan) {
    this.name = name;
    this.propsType = propsType;
    this.contracts = contracts.slice();
    this.span = span;
  }
}

export class Token {
  readonly name: string;
  readonly type: TypeRef;
  readonly value: Expr | null;
  readonly span: UiSpan;

  constructor(name: string, type: TypeRef, value: Expr | null, span: UiSpan) {
    this.name = name;
    this.type = type;
    this.value = value;
    this.span = span;
  }
}

export class PackModule {
  readonly version: string;
  readonly digest: string;
  readonly imports: UiImport[];
  readonly classes: Map<string, PackClass>;
  readonly components: Map<string, Component>;
  readonly tokens: Map<string, Token>;
  readonly source: string;

  constructor(version: string, digest: string, imports: UiImport[],
              classes: Map<string, PackClass>, components: Map<string, Component>,
              tokens: Map<string, Token>, source: string) {
    this.version = version;
    this.digest = digest;
    this.imports = imports.slice();
    this.classes = new Map<string, PackClass>(classes);
    this.components = new Map<string, Component>(components);
    this.tokens = new Map<string, Token>(tokens);
    this.source = source;
  }
}

export class DealClass {
  readonly name: string;
  readonly fields: Map<string, UiField>;
  readonly exported: boolean;

  constructor(name: string, fields: Map<string, UiField>, exported: boolean) {
    this.name = name;
    this.fields = new Map<string, UiField>(fields);
    this.exported = exported;
  }
}

export class Handler {
  readonly name: string;
  readonly stateType: string;
  readonly actionType: string;
  readonly returnType: string;
  readonly kind: string;
  readonly mayStartEffect: boolean;
  readonly span: UiSpan;

  constructor(name: string, stateType: string, actionType: string, returnType: string,
              kind: string, mayStartEffect: boolean, span: UiSpan) {
    this.name = name;
    this.stateType = stateType;
    this.actionType = actionType;
    this.returnType = returnType;
    this.kind = kind;
    this.mayStartEffect = mayStartEffect;
    this.span = span;
  }

  effect(): boolean {
    return this.kind === 'ui-effect';
  }
}

export class DealFunction {
  readonly name: string;
  readonly parameters: TypeRef[];
  readonly returnType: TypeRef;
  readonly exported: boolean;
  readonly async: boolean;
  readonly span: UiSpan;

  constructor(name: string, parameters: TypeRef[], returnType: TypeRef,
              exported: boolean, isAsync: boolean, span: UiSpan) {
    this.name = name;
    this.parameters = parameters.slice();
    this.returnType = returnType;
    this.exported = exported;
    this.async = isAsync;
    this.span = span;
  }
}

export class DealModule {
  readonly classes: Map<string, DealClass>;
  readonly functions: Map<string, DealFunction>;
  readonly handlers: Handler[];
  readonly source: string;

  constructor(classes: Map<string, DealClass>, functions: Map<string, DealFunction>,
              handlers: Handler[], source: string) {
    this.classes = new Map<string, DealClass>(classes);
    this.functions = new Map<string, DealFunction>(functions);
    this.handlers = handlers.slice();
    this.source = source;
  }
}

export class ActionBinding {
  readonly typeName: string;
  readonly fields: Map<string, Expr>;
  readonly span: UiSpan;

  constructor(typeName: string, fields: Map<string, Expr>, span: UiSpan) {
    this.typeName = typeName;
    this.fields = new Map<string, Expr>(fields);
    this.span = span;
  }
}

export abstract class RenderNode {
}

export class RenderCall extends RenderNode {
  readonly name: string;
  readonly arguments_: Map<string, Expr>;
  readonly children: RenderNode[];
  readonly identity: string;
  readonly span: UiSpan;

  constructor(name: string, args: Map<string, Expr>, children: RenderNode[],
              identity: string, span: UiSpan) {
    super();
    this.name = name;
    this.arguments_ = new Map<string, Expr>(args);
    this.children = children.slice();
    this.identity = identity;
    this.span = span;
  }
}

export class RenderWhen extends RenderNode {
  readonly condition: Expr;
  readonly thenNodes: RenderNode[];
  readonly elseNodes: RenderNode[];
  readonly identity: string;
  readonly span: UiSpan;

  constructor(condition: Expr, thenNodes: RenderNode[], elseNodes: RenderNode[],
              identity: string, span: UiSpan) {
    super();
    this.condition = condition;
    this.thenNodes = thenNodes.slice();
    this.elseNodes = elseNodes.slice();
    this.identity = identity;
    this.span = span;
  }
}

export class RenderForEach extends RenderNode {
  readonly source: PathExpr;
  readonly item: UiParameter;
  readonly key: PathExpr;
  readonly children: RenderNode[];
  readonly identity: string;
  readonly span: UiSpan;

  constructor(source: PathExpr, item: UiParameter, key: PathExpr,
              children: RenderNode[], identity: string, span: UiSpan) {
    super();
    this.source = source;
    this.item = item;
    this.key = key;
    this.children = children.slice();
    this.identity = identity;
    this.span = span;
  }
}

export class RenderScope extends RenderNode {
  readonly bindings: Map<string, Expr>;
  readonly children: RenderNode[];

  constructor(bindings: Map<string, Expr>, children: RenderNode[]) {
    super();
    this.bindings = new Map<string, Expr>(bindings);
    this.children = children.slice();
  }
}

export class CheckedMetadata {
  readonly rootStateType: string;
  readonly reachableInputActions: string[];
  readonly effectCompletionActions: string[];
  readonly usedComponents: string[];
  readonly componentCapabilities: Map<string, string>;
  readonly packVersions: Map<string, string>;
  readonly packDigests: Map<string, string>;

  constructor(rootStateType: string, reachableInputActions: string[],
              effectCompletionActions: string[], usedComponents: string[],
              componentCapabilities: Map<string, string>,
              packVersions: Map<string, string>, packDigests: Map<string, string>) {
    this.rootStateType = rootStateType;
    this.reachableInputActions = reachableInputActions.slice();
    this.effectCompletionActions = effectCompletionActions.slice();
    this.usedComponents = usedComponents.slice();
    this.componentCapabilities = new Map<string, string>(componentCapabilities);
    this.packVersions = new Map<string, string>(packVersions);
    this.packDigests = new Map<string, string>(packDigests);
  }
}

export class CheckedProgram {
  readonly viewSource: string;
  readonly dealSource: string;
  readonly title: string;
  readonly rootStateType: string;
  readonly views: Map<string, View>;
  readonly components: Map<string, Component>;
  readonly packClasses: Map<string, PackClass>;
  readonly tokens: Map<string, Token>;
  readonly deal: DealModule;
  readonly rootNodes: RenderNode[];
  readonly updates: Map<string, Handler>;
  readonly effects: Map<string, Handler>;
  readonly effectPolicies: Map<string, Handler>;
  readonly effectFailures: Map<string, Handler>;
  readonly metadata: CheckedMetadata;

  constructor(viewSource: string, dealSource: string, title: string,
              rootStateType: string, views: Map<string, View>,
              components: Map<string, Component>, packClasses: Map<string, PackClass>,
              tokens: Map<string, Token>, deal: DealModule, rootNodes: RenderNode[],
              updates: Map<string, Handler>, effects: Map<string, Handler>,
              effectPolicies: Map<string, Handler>, effectFailures: Map<string, Handler>,
              metadata: CheckedMetadata) {
    this.viewSource = viewSource;
    this.dealSource = dealSource;
    this.title = title;
    this.rootStateType = rootStateType;
    this.views = new Map<string, View>(views);
    this.components = new Map<string, Component>(components);
    this.packClasses = new Map<string, PackClass>(packClasses);
    this.tokens = new Map<string, Token>(tokens);
    this.deal = deal;
    this.rootNodes = rootNodes.slice();
    this.updates = new Map<string, Handler>(updates);
    this.effects = new Map<string, Handler>(effects);
    this.effectPolicies = new Map<string, Handler>(effectPolicies);
    this.effectFailures = new Map<string, Handler>(effectFailures);
    this.metadata = metadata;
  }
}
