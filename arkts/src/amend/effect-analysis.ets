// Straight-line slice of deal.amend.EffectAnalysis. Internal only: do not use
// these summaries for admission. Unsupported reached nodes carry an Unknown.
import {
  AssignmentExpr, AssignmentOperator, Block, CallExpr, ClassDeclaration, ClassField, ExportDeclaration,
  ExpressionNode, ExpressionStatement, FunctionDeclaration, FunctionExpr, IdentifierExpr,
  LiteralExpr, MemberAccessExpr, ProgramNode, ReturnStatement, StatementNode, ThrowStatement, VariableDeclaration
} from '../ast/nodes';
import { CheckResult } from '../checker/check-result';
import { SelectedTarget } from '../checker/checked-selections';
import { IntrinsicOperation } from '../checker/intrinsic-operation';
import { FunctionSymbol, Symbol } from '../checker/symbols';
import { SuppliedSourceClosure } from '../project/supplied-source-closure';
import {
  TypeArray, TypeClass, TypeErrorType, TypeFunc, TypeNever, TypeNullable, TypeTable, TypeUndefined, TypeUnknown
} from '../types/types';
import {
  AccessPath, Alias, CallTarget, Dispatch, EffectBinding, EffectSite, EffectSummary, Unknown, UnknownKind
} from './effect-facts';

// Resolve the program and checker facts together from the same clean closure.
export function summarizeEffects(source: SuppliedSourceClosure, module: string, root: FunctionDeclaration): EffectSummary {
  const unit = source.moduleOf(module);
  if (!source.effectSyntaxMatches(module)) {
    return new EffectSummary(new Set<AccessPath>(), new Set<AccessPath>(), new Set<CallTarget>(),
      new Set<AccessPath>(), new Set<AccessPath>(), new Set<Alias>(),
      new Set<Unknown>([new Unknown(root, UnknownKind.UNRESOLVED_TYPE)]));
  }
  return new Analysis(unit.program, unit.checked).summarize(root);
}

const CALL_LIMIT = 32;
const PATH_LIMIT = 24;
const VISIT_LIMIT = 100000;
// One depth budget across syntax and calls; a shallow call graph can still
// compose nested blocks or expressions into a deep traversal.
const WALK_DEPTH_LIMIT = 256;

function sameOrigins(left: ReadonlySet<AccessPath>, right: ReadonlySet<AccessPath>): boolean {
  if (left.size !== right.size) return false;
  for (const path of left) if (!right.has(path)) return false;
  return true;
}

function contains(prefix: AccessPath, slot: AccessPath): boolean {
  if (prefix.root !== slot.root || prefix.fields.length > slot.fields.length) return false;
  for (let i = 0; i < prefix.fields.length; i++) {
    if (prefix.fields[i] !== slot.fields[i]) return false;
  }
  return true;
}

class Analysis {
  private readonly checks: CheckResult;
  private readonly topLevel = new Set<FunctionDeclaration>();
  private readonly localFields = new Set<ClassField>();
  private readonly declarations = new Map<Symbol, EffectBinding>();
  // Intern paths by identity so sets compare the same components as JVM records.
  private readonly roots = new Map<EffectBinding, AccessPath>();
  private readonly steps = new Map<AccessPath, Map<ClassField, AccessPath>>();
  private readonly intrinsicTargets = new Map<IntrinsicOperation, CallTarget>();
  private readonly selectedTargets = new Map<EffectBinding, CallTarget>();
  private readonly unresolved = new CallTarget(Dispatch.UNRESOLVED, [], null, false);
  private readonly active = new Set<FunctionDeclaration>();
  private remaining: number = VISIT_LIMIT;
  // A return completes the current invocation; a throw or never result has
  // no normal continuation in this slice (which does not model handlers).
  private normal: boolean = true;
  // An unmodeled statement can return from this invocation before the
  // straight-line path reaches a throw. Do not propagate that path's abrupt
  // completion as the only possible outcome of a non-never call.
  private unmodeledReturn: boolean = false;

  // There are no state forks in this slice. Values in these maps are replaced,
  // never mutated in place: the same origins can also be held by alias facts.
  private readonly variables = new Map<EffectBinding, ReadonlySet<AccessPath>>();
  private readonly heap = new Map<EffectBinding, Map<AccessPath, ReadonlySet<AccessPath>>>();
  private readonly reads = new Set<AccessPath>();
  private readonly writes = new Set<AccessPath>();
  private readonly calls = new Set<CallTarget>();
  private readonly escapes = new Set<AccessPath>();
  private readonly returns = new Set<AccessPath>();
  private readonly aliases = new Set<Alias>();
  private readonly unknowns = new Set<Unknown>();
  private readonly siteAliases = new Map<EffectSite, Alias[]>();
  private readonly siteUnknowns = new Map<EffectSite, Set<UnknownKind>>();

  constructor(program: ProgramNode, checks: CheckResult) {
    this.checks = checks;
    for (const statement of program.statements) {
      const node = statement instanceof ExportDeclaration ? statement.declaration : statement;
      if (node instanceof FunctionDeclaration) this.topLevel.add(node);
      if (node instanceof ClassDeclaration) node.fields.forEach(field => this.localFields.add(field));
    }
    checks.selections.declarations.forEach((symbol, node) => this.declarations.set(symbol, node));
  }

  summarize(root: FunctionDeclaration): EffectSummary {
    if (this.checks.diagnostics.some(d => d.severity === 'error')
        || !this.topLevel.has(root) || !this.checks.selections.declarations.has(root)) {
      this.unknown(root, UnknownKind.UNRESOLVED_TYPE);
    } else {
      this.invoke(root, [], 0, 0);
    }
    return new EffectSummary(this.reads, this.writes, this.calls, this.escapes, this.returns,
      this.aliases, this.unknowns);
  }

  private admit(node: EffectSite, walkDepth: number): boolean {
    if (walkDepth < WALK_DEPTH_LIMIT && this.remaining-- > 0) return true;
    this.unknown(node, UnknownKind.ANALYSIS_LIMIT);
    return false;
  }

  private unknown(at: EffectSite, kind: UnknownKind): void {
    let kinds = this.siteUnknowns.get(at);
    if (kinds === undefined) {
      kinds = new Set<UnknownKind>();
      this.siteUnknowns.set(at, kinds);
    }
    if (kinds.has(kind)) return;
    kinds.add(kind);
    this.unknowns.add(new Unknown(at, kind));
  }

  private alias(at: EffectSite, slot: AccessPath, targets: ReadonlySet<AccessPath>): void {
    if (targets.size === 0) return;
    let aliases = this.siteAliases.get(at);
    if (aliases === undefined) {
      aliases = [];
      this.siteAliases.set(at, aliases);
    }
    if (aliases.some(fact => fact.slot === slot && sameOrigins(fact.targets, targets))) return;
    const fact = new Alias(at, slot, targets);
    aliases.push(fact);
    this.aliases.add(fact);
  }

  private bindingPath(binding: EffectBinding): AccessPath {
    let path = this.roots.get(binding);
    if (path === undefined) {
      path = new AccessPath(binding, []);
      this.roots.set(binding, path);
    }
    return path;
  }

  private step(origins: ReadonlySet<AccessPath>, field: ClassField, at: EffectSite): Set<AccessPath> {
    const out = new Set<AccessPath>();
    for (const path of origins) {
      if (path.fields.length >= PATH_LIMIT) {
        this.unknown(at, UnknownKind.ANALYSIS_LIMIT);
        continue;
      }
      let fields = this.steps.get(path);
      if (fields === undefined) {
        fields = new Map<ClassField, AccessPath>();
        this.steps.set(path, fields);
      }
      let child = fields.get(field);
      if (child === undefined) {
        const steps = path.fields.slice();
        steps.push(field);
        child = new AccessPath(path.root, steps);
        fields.set(field, child);
      }
      out.add(child);
    }
    return out;
  }

  private escape(origins: ReadonlySet<AccessPath>): void {
    // Set iteration visits additions in insertion order. Follow borrowed heap
    // stores under this path; the slice does not construct/capture closures.
    const reachable = new Set<AccessPath>(origins);
    for (const path of reachable) {
      this.escapes.add(path);
      const slots = this.heap.get(path.root);
      if (slots === undefined) continue;
      slots.forEach((values, slot) => {
        if (contains(path, slot)) values.forEach(value => reachable.add(value));
      });
    }
  }

  private store(slot: AccessPath, values: ReadonlySet<AccessPath>): void {
    if (slot.fields.length === 0) {
      this.variables.set(slot.root, values);
      return;
    }
    let slots = this.heap.get(slot.root);
    if (slots === undefined) {
      slots = new Map<AccessPath, ReadonlySet<AccessPath>>();
      this.heap.set(slot.root, slots);
    }
    const prior = slots.get(slot);
    const joined = prior === undefined ? new Set<AccessPath>([slot]) : new Set<AccessPath>(prior);
    values.forEach(value => joined.add(value));
    slots.set(slot, joined);
    // All modeled roots are bindings; stores may make these origins reachable
    // through borrowed storage, as in JVM escapeStore/addHeap.
    this.escape(values);
  }

  private declaration(symbol: Symbol | null): EffectBinding | null {
    if (symbol === null) return null;
    const declared = this.declarations.get(symbol);
    if (declared !== undefined) return declared;
    return symbol instanceof FunctionSymbol ? symbol.declaration : null;
  }

  private invoke(fn: FunctionDeclaration, args: ReadonlySet<AccessPath>[], callDepth: number,
                 walkDepth: number): ReadonlySet<AccessPath> {
    const empty = new Set<AccessPath>();
    if (!this.admit(fn, walkDepth)) return empty;
    if (fn.isExternal) {
      this.unknown(fn, UnknownKind.UNRESOLVED_CALL);
      args.forEach(arg => this.escape(arg));
      return empty;
    }
    if (callDepth >= CALL_LIMIT || this.active.has(fn)) {
      this.unknown(fn, UnknownKind.ANALYSIS_LIMIT);
      args.forEach(arg => this.escape(arg));
      return empty;
    }
    const symbol = this.checks.selections.declarations.get(fn);
    if (!this.topLevel.has(fn) || fn.isAsync || !(symbol instanceof FunctionSymbol)) {
      this.unknown(fn, UnknownKind.UNSUPPORTED);
      args.forEach(arg => this.escape(arg));
      return empty;
    }
    this.active.add(fn);
    for (let i = 0; i < fn.params.length; i++) {
      const parameter = fn.params[i];
      if (!this.checks.selections.declarations.has(parameter)) {
        this.unknown(parameter, UnknownKind.UNRESOLVED_TYPE);
        continue;
      }
      const slot = this.bindingPath(parameter);
      const values = i < args.length ? args[i] : new Set<AccessPath>([slot]);
      this.store(slot, values);
      this.alias(parameter, slot, values);
    }
    const callerUnmodeledReturn = this.unmodeledReturn;
    this.unmodeledReturn = false;
    const returned = this.statement(fn.body, callDepth, walkDepth + 1);
    const mayReturn = this.unmodeledReturn;
    this.unmodeledReturn = callerUnmodeledReturn;
    this.active.delete(fn);
    // A checked never result rules out normal completion even for an
    // incomplete analysis. Otherwise, an unmodeled early return may reach
    // the caller's successor even if the walked path did not.
    this.normal = !(symbol.funcType.returnType instanceof TypeNever) && (this.normal || mayReturn);
    if (!this.normal || returned === null) return empty;
    if (callDepth === 0) {
      returned.forEach(path => this.returns.add(path));
      this.escape(returned);
    }
    return returned;
  }

  // null means fallthrough, distinct from an abrupt return with no origins.
  private statement(node: StatementNode, callDepth: number, walkDepth: number): ReadonlySet<AccessPath> | null {
    if (!this.normal) return null;
    if (!this.admit(node, walkDepth)) {
      this.unmodeledReturn = true;
      return null;
    }
    if (node instanceof Block) {
      for (const child of node.statements) {
        const returned = this.statement(child, callDepth, walkDepth + 1);
        if (returned !== null || !this.normal) return returned;
      }
    } else if (node instanceof ExpressionStatement) {
      this.expression(node.expr, callDepth, walkDepth + 1);
    } else if (node instanceof ReturnStatement) {
      return node.expr === null ? new Set<AccessPath>() : this.expression(node.expr, callDepth, walkDepth + 1);
    } else if (node instanceof ThrowStatement) {
      this.escape(this.expression(node.expr, callDepth, walkDepth + 1));
      this.normal = false;
    } else if (node instanceof VariableDeclaration) {
      const values = node.initializer === null ? new Set<AccessPath>()
        : this.expression(node.initializer, callDepth, walkDepth + 1);
      if (!this.normal) return null;
      if (!this.checks.selections.declarations.has(node)) {
        this.unknown(node, UnknownKind.UNRESOLVED_TYPE);
      } else {
        const slot = this.bindingPath(node);
        this.store(slot, values);
        this.alias(node, slot, values);
      }
    } else {
      this.unknown(node, UnknownKind.UNSUPPORTED);
      this.unmodeledReturn = true;
    }
    return null;
  }

  private storage(node: ExpressionNode, callDepth: number, walkDepth: number): Set<AccessPath> {
    if (node instanceof IdentifierExpr) {
      const binding = this.declaration(this.checks.identifierSymbol(node));
      if (binding !== null) return new Set<AccessPath>([this.bindingPath(binding)]);
      this.unknown(node, UnknownKind.UNRESOLVED_TYPE);
    } else if (node instanceof MemberAccessExpr) {
      const receiver = this.expression(node.obj, callDepth, walkDepth + 1);
      if (!this.normal) return new Set<AccessPath>();
      const field = this.checks.selections.members.get(node);
      if (field instanceof ClassField && this.localFields.has(field)) return this.step(receiver, field, node);
      this.unknown(node, UnknownKind.UNSUPPORTED);
    } else {
      this.unknown(node, UnknownKind.UNSUPPORTED);
    }
    return new Set<AccessPath>();
  }

  private expression(node: ExpressionNode, callDepth: number, walkDepth: number): ReadonlySet<AccessPath> {
    if (!this.admit(node, walkDepth)) return new Set<AccessPath>();
    const type = this.checks.typeMap.get(node);
    if (type === undefined || type instanceof TypeErrorType) this.unknown(node, UnknownKind.UNRESOLVED_TYPE);
    const values = this.origins(node, callDepth, walkDepth);
    if (type instanceof TypeNever) this.normal = false;
    if (!this.normal) return new Set<AccessPath>();
    if (type instanceof TypeArray || type instanceof TypeClass || type instanceof TypeFunc
        || type instanceof TypeNullable || type instanceof TypeTable || type instanceof TypeUnknown) {
      values.forEach(slot => this.alias(node, slot, values));
    }
    return values;
  }

  private origins(node: ExpressionNode, callDepth: number, walkDepth: number): ReadonlySet<AccessPath> {
    const empty = new Set<AccessPath>();
    if (node instanceof LiteralExpr) return empty;
    if (node instanceof IdentifierExpr) {
      const binding = this.declaration(this.checks.identifierSymbol(node));
      if (binding === null) {
        if (!(this.checks.typeMap.get(node) instanceof TypeUndefined)) this.unknown(node, UnknownKind.UNSUPPORTED);
        return empty;
      }
      const slot = this.bindingPath(binding);
      this.reads.add(slot);
      const values = this.variables.get(binding);
      return values === undefined ? new Set<AccessPath>([slot]) : values;
    }
    if (node instanceof MemberAccessExpr) {
      const values = new Set<AccessPath>();
      for (const slot of this.storage(node, callDepth, walkDepth)) {
        this.reads.add(slot);
        const slots = this.heap.get(slot.root);
        const stored = slots === undefined ? undefined : slots.get(slot);
        if (stored === undefined) values.add(slot);
        else stored.forEach(value => values.add(value));
      }
      return values;
    }
    if (node instanceof AssignmentExpr) {
      if (node.operator !== AssignmentOperator.ASSIGN) this.unknown(node, UnknownKind.UNSUPPORTED);
      const slots = this.storage(node.target, callDepth, walkDepth + 1);
      if (!this.normal) {
        this.unknown(node, UnknownKind.UNSUPPORTED);
        return empty;
      }
      const value = this.expression(node.value, callDepth, walkDepth + 1);
      if (!this.normal) {
        this.unknown(node, UnknownKind.UNSUPPORTED);
        return empty;
      }
      if (node.operator !== AssignmentOperator.ASSIGN) return empty;
      for (const slot of slots) {
        this.writes.add(slot);
        this.store(slot, value);
        this.alias(node, slot, value);
      }
      return value;
    }
    if (node instanceof CallExpr) return this.call(node, callDepth, walkDepth);
    this.unknown(node, UnknownKind.UNSUPPORTED);
    return empty;
  }

  private callTarget(call: CallExpr): CallTarget {
    const selected: SelectedTarget | undefined = this.checks.selections.callees.get(call);
    const binding = selected instanceof Symbol ? this.declaration(selected) : selected;
    if (binding !== undefined && binding !== null) {
      let target = this.selectedTargets.get(binding);
      if (target === undefined) {
        const direct = binding instanceof FunctionDeclaration || binding instanceof FunctionExpr;
        target = new CallTarget(direct ? Dispatch.STATIC : Dispatch.DYNAMIC, [binding], null, direct);
        this.selectedTargets.set(binding, target);
      }
      return target;
    }
    const operation = this.checks.selections.intrinsics.get(call);
    if (operation === undefined) return this.unresolved;
    let target = this.intrinsicTargets.get(operation);
    if (target === undefined) {
      target = new CallTarget(Dispatch.INTRINSIC, [], operation, true);
      this.intrinsicTargets.set(operation, target);
    }
    return target;
  }

  private call(node: CallExpr, callDepth: number, walkDepth: number): ReadonlySet<AccessPath> {
    const target = this.callTarget(node);
    const empty = new Set<AccessPath>();
    // The checker-selected Date namespace and member are not source storage.
    // The JVM visits them but derives no paths from either one.
    const callee = target.intrinsic === IntrinsicOperation.DATE_NOW ? empty
      : this.expression(node.callee, callDepth, walkDepth + 1);
    // The JVM records the enclosing call before evaluating its operands.
    // Keep the abrupt cutoff but mark the enclosing expression partial.
    if (!this.normal) {
      this.unknown(node, UnknownKind.UNSUPPORTED);
      return empty;
    }
    const args: ReadonlySet<AccessPath>[] = [];
    for (const arg of node.args) {
      args.push(this.expression(arg, callDepth, walkDepth + 1));
      if (!this.normal) {
        this.unknown(node, UnknownKind.UNSUPPORTED);
        return empty;
      }
    }
    this.calls.add(target);
    if (target.intrinsic === IntrinsicOperation.DATE_NOW) return empty;
    if (target.dispatch === Dispatch.INTRINSIC) {
      this.unknown(node, UnknownKind.UNSUPPORTED);
    } else if (target.dispatch === Dispatch.STATIC) {
      const declaration = target.candidates[0];
      if (declaration instanceof FunctionDeclaration && !declaration.isExternal && this.topLevel.has(declaration)) {
        return this.invoke(declaration, args, callDepth + 1, walkDepth + 1);
      }
      this.unknown(node, UnknownKind.UNSUPPORTED);
      this.unknown(node, UnknownKind.UNRESOLVED_CALL);
    } else {
      // A selected field/variable is a storage target, not a proof of the
      // executable callee. Origin-derived executable candidates (for example
      // after storing a callable) are outside this straight-line slice.
      for (const path of callee) {
        if (path.fields.length === 0 && path.root instanceof FunctionDeclaration) {
          this.unknown(node, UnknownKind.UNSUPPORTED);
        }
      }
      this.unknown(node, UnknownKind.UNRESOLVED_CALL);
    }
    args.forEach(arg => this.escape(arg));
    this.escape(callee);
    return empty;
  }
}
