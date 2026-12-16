// Internal effect facts for one checked module. AST objects identify bindings
// and occurrences; none of these facts are transport handles.
import { ArrayLiteralExpr, CallExpr, ClassField, ExpressionNode, FunctionExpr, ObjectLiteralExpr,
  Parameter, Property, StatementNode } from '../ast/nodes';
import { IntrinsicOperation } from '../checker/intrinsic-operation';

export type EffectBinding = StatementNode | Parameter | ClassField | FunctionExpr;
export type EffectSite = StatementNode | ExpressionNode | Parameter | Property;

// Allocation and call-site occurrences are identities, not source coordinates.
export type AllocationSite = ObjectLiteralExpr | ArrayLiteralExpr;

export class AllocationRoot {
  readonly site: AllocationSite;
  readonly context: ReadonlyArray<CallExpr>;

  constructor(site: AllocationSite, context: ReadonlyArray<CallExpr>) {
    this.site = site;
    this.context = context.slice();
  }
}

export type EffectRoot = EffectBinding | AllocationRoot;

export class ElementStep {
  static readonly INSTANCE: ElementStep = new ElementStep();
  readonly name: string = '[]';

  private constructor() {}
}

export class KeyStep {
  readonly name: string;

  constructor(name: string) {
    this.name = name;
  }
}

export type PathStep = ClassField | ElementStep | KeyStep;

export class AccessPath {
  readonly root: EffectRoot;
  readonly fields: ReadonlyArray<PathStep>;

  constructor(root: EffectRoot, fields: PathStep[]) {
    this.root = root;
    this.fields = fields.slice();
  }
}

export enum Dispatch { STATIC, INTRINSIC, DYNAMIC, UNRESOLVED }
export enum UnknownKind { UNRESOLVED_CALL, UNRESOLVED_TYPE, UNSUPPORTED, ANALYSIS_LIMIT }

export class CallTarget {
  readonly dispatch: Dispatch;
  readonly candidates: ReadonlyArray<EffectBinding>;
  readonly intrinsic: IntrinsicOperation | null;
  readonly complete: boolean;

  constructor(dispatch: Dispatch, candidates: EffectBinding[], intrinsic: IntrinsicOperation | null, complete: boolean) {
    this.dispatch = dispatch;
    this.candidates = candidates.slice();
    this.intrinsic = intrinsic;
    this.complete = complete;
  }
}

export class Alias {
  readonly at: EffectSite;
  readonly slot: AccessPath;
  readonly targets: ReadonlySet<AccessPath>;

  constructor(at: EffectSite, slot: AccessPath, targets: ReadonlySet<AccessPath>) {
    this.at = at;
    this.slot = slot;
    this.targets = new Set<AccessPath>(targets);
  }
}

export class Unknown {
  readonly at: EffectSite;
  readonly kind: UnknownKind;

  constructor(at: EffectSite, kind: UnknownKind) {
    this.at = at;
    this.kind = kind;
  }
}

export class EffectSummary {
  readonly reads: ReadonlySet<AccessPath>;
  readonly writes: ReadonlySet<AccessPath>;
  readonly calls: ReadonlySet<CallTarget>;
  readonly escapes: ReadonlySet<AccessPath>;
  readonly returns: ReadonlySet<AccessPath>;
  readonly aliases: ReadonlySet<Alias>;
  readonly unknowns: ReadonlySet<Unknown>;

  constructor(reads: Set<AccessPath>, writes: Set<AccessPath>, calls: Set<CallTarget>, escapes: Set<AccessPath>,
              returns: Set<AccessPath>, aliases: Set<Alias>, unknowns: Set<Unknown>) {
    this.reads = new Set<AccessPath>(reads);
    this.writes = new Set<AccessPath>(writes);
    this.calls = new Set<CallTarget>(calls);
    this.escapes = new Set<AccessPath>(escapes);
    this.returns = new Set<AccessPath>(returns);
    this.aliases = new Set<Alias>(aliases);
    this.unknowns = new Set<Unknown>(unknowns);
  }
}
