// Checked subset of deal.amend.EffectAnalysis. A complete memory summary
// establishes neither admission nor determinism. Unsupported reached nodes carry an Unknown.
import {
  ArrayLiteralExpr, AssertionExpr, AssignmentExpr, AssignmentOperator, BinaryExpr, BinaryOp, Block,
  BooleanLiteral, BreakStatement, CallExpr, ClassDeclaration, ClassField, ConditionalExpr, ContinueStatement,
  ExportDeclaration, ExpressionNode, ExpressionStatement, ForOfStatement, ForStatement, FunctionDeclaration,
  FunctionExpr, IdentifierExpr, IfStatement, IndexExpr, LiteralExpr, MemberAccessExpr, ObjectLiteralExpr, ProgramNode,
  ReturnStatement, StatementNode, ThrowStatement, UnaryExpr, UnaryOp, VariableDeclaration, WhileStatement
} from '../ast/nodes';
import { CheckResult } from '../checker/check-result';
import { SelectedTarget } from '../checker/checked-selections';
import { IntrinsicOperation } from '../checker/intrinsic-operation';
import { FunctionSymbol, Symbol } from '../checker/symbols';
import { SuppliedSourceClosure } from '../project/supplied-source-closure';
import {
  DealType, TypeArray, TypeBoolean, TypeClass, TypeErrorType, TypeFunc, TypeNever, TypeNull, TypeNullable,
  TypeNumber, TypeString, TypeTable, TypeUndefined, TypeUnknown
} from '../types/types';
import {
  AccessPath, Alias, AllocationRoot, AllocationSite, CallTarget, Dispatch, EffectBinding, EffectRoot, EffectSite,
  EffectSummary, ElementStep, KeyStep, PathStep, Unknown, UnknownKind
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
const LOOP_LIMIT = 32;
const VISIT_LIMIT = 100000;
// Charge aggregate work before each path/slot operation or batch of set
// entries processed (including copies and duplicate checks). Per-path work is
// bounded by PATH_LIMIT; copying the final fact sets is linear in recorded facts.
const PROVENANCE_WORK_LIMIT = 32768;
// One depth budget across syntax and calls; a shallow call graph can still
// compose nested blocks or expressions into a deep traversal.
const WALK_DEPTH_LIMIT = 256;

function contains(prefix: AccessPath, slot: AccessPath): boolean {
  if (prefix.root !== slot.root || prefix.fields.length > slot.fields.length) return false;
  for (let i = 0; i < prefix.fields.length; i++) {
    const left = prefix.fields[i];
    const right = slot.fields[i];
    if (left !== right && left !== ElementStep.INSTANCE && right !== ElementStep.INSTANCE) return false;
  }
  return true;
}

function scalar(type: DealType | undefined): boolean {
  return type instanceof TypeNumber || type instanceof TypeString || type instanceof TypeBoolean
    || type instanceof TypeNull || type instanceof TypeUndefined
    || (type instanceof TypeNullable && scalar(type.inner));
}

function eager(op: BinaryOp): boolean {
  return op === BinaryOp.ADD || op === BinaryOp.SUB || op === BinaryOp.MUL || op === BinaryOp.DIV
    || op === BinaryOp.REM || op === BinaryOp.POW || op === BinaryOp.EQ || op === BinaryOp.NEQ
    || op === BinaryOp.LT || op === BinaryOp.LTE || op === BinaryOp.GT || op === BinaryOp.GTE;
}

// Unwind immediately on aggregate budget exhaustion. The summary retains
// facts already recorded; no caller interprets truncation as an empty value.
class ProvenanceLimit extends Error {
  constructor() {
    super('Effect provenance work limit');
  }
}

type Origins = ReadonlySet<AccessPath>;
type Slots = Map<AccessPath, Origins>;

// State distinguishes reaching paths from abrupt exits. Forks copy the map
// structure but share immutable origin sets, including with published aliases.
class State {
  reachable: boolean = true;
  variables = new Map<EffectBinding, Origins>();
  heap = new Map<EffectRoot, Slots>();
  escaped = new Set<AccessPath>();

  constructor(reachable: boolean = true) {
    this.reachable = reachable;
  }
}

class Returns {
  readonly state = new State(false);
  readonly values = new Set<AccessPath>();
}

class LoopExits {
  readonly breaks = new State(false);
  readonly continues = new State(false);
}

class Allocations {
  readonly sites = new Map<AllocationSite, AccessPath>();
  readonly calls = new Map<CallExpr, Allocations>();
}

class Analysis {
  private readonly checks: CheckResult;
  private readonly sharedSlots = new WeakSet<Slots>();
  private readonly topLevel = new Set<FunctionDeclaration>();
  private readonly localClasses = new Set<ClassDeclaration>();
  private readonly localFields = new Set<ClassField>();
  private readonly declarations = new Map<Symbol, EffectBinding>();
  // Intern paths by identity so sets compare the same components as JVM records.
  private readonly roots = new Map<EffectBinding, AccessPath>();
  private readonly steps = new Map<AccessPath, Map<PathStep, AccessPath>>();
  private readonly keys = new Map<string, KeyStep>();
  private readonly context: CallExpr[] = [];
  private readonly allocations = new Allocations();
  private readonly intrinsicTargets = new Map<IntrinsicOperation, CallTarget>();
  private readonly selectedTargets = new Map<EffectBinding, CallTarget>();
  private readonly unresolved = new CallTarget(Dispatch.UNRESOLVED, [], null, false);
  private readonly active = new Set<FunctionDeclaration>();
  private remaining: number = VISIT_LIMIT;
  private provenanceRemaining: number = PROVENANCE_WORK_LIMIT;
  private readonly reads = new Set<AccessPath>();
  private readonly writes = new Set<AccessPath>();
  private readonly calls = new Set<CallTarget>();
  private readonly escapes = new Set<AccessPath>();
  private readonly returns = new Set<AccessPath>();
  private readonly aliases = new Set<Alias>();
  private readonly unknowns = new Set<Unknown>();
  private readonly siteAliases = new Map<EffectSite, Map<AccessPath, Alias[]>>();
  private readonly siteUnknowns = new Map<EffectSite, Set<UnknownKind>>();

  constructor(program: ProgramNode, checks: CheckResult) {
    this.checks = checks;
    for (const statement of program.statements) {
      const node = statement instanceof ExportDeclaration ? statement.declaration : statement;
      if (node instanceof FunctionDeclaration) this.topLevel.add(node);
      if (node instanceof ClassDeclaration) {
        this.localClasses.add(node);
        node.fields.forEach(field => this.localFields.add(field));
      }
    }
    checks.selections.declarations.forEach((symbol, node) => this.declarations.set(symbol, node));
  }

  summarize(root: FunctionDeclaration): EffectSummary {
    if (this.checks.diagnostics.some(d => d.severity === 'error')
        || !this.topLevel.has(root) || !this.checks.selections.declarations.has(root)) {
      this.unknown(root, UnknownKind.UNRESOLVED_TYPE);
    } else {
      try {
        this.invoke(root, [], new State(), 0, 0);
      } catch (error) {
        if (!(error instanceof ProvenanceLimit)) throw error as Error;
      }
    }
    return new EffectSummary(this.reads, this.writes, this.calls, this.escapes, this.returns,
      this.aliases, this.unknowns);
  }

  private charge(at: EffectSite, units: number = 1): void {
    if (units <= this.provenanceRemaining) {
      this.provenanceRemaining -= units;
      return;
    }
    this.unknown(at, UnknownKind.ANALYSIS_LIMIT);
    throw new ProvenanceLimit();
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
    this.charge(at);
    let slots = this.siteAliases.get(at);
    if (slots === undefined) {
      slots = new Map<AccessPath, Alias[]>();
      this.siteAliases.set(at, slots);
    }
    let aliases = slots.get(slot);
    if (aliases === undefined) {
      aliases = [];
      slots.set(slot, aliases);
    }
    for (const fact of aliases) {
      this.charge(at);
      if (fact.targets.size !== targets.size) continue;
      this.charge(at, targets.size);
      let same = true;
      for (const target of targets) {
        if (!fact.targets.has(target)) {
          same = false;
          break;
        }
      }
      if (same) return;
    }
    this.charge(at, targets.size);
    const fact = new Alias(at, slot, targets);
    aliases.push(fact);
    this.aliases.add(fact);
  }

  private fork(state: State, at: EffectSite): State {
    const out = new State(state.reachable);
    if (!state.reachable) return out;
    this.charge(at, 1 + state.variables.size + state.heap.size + state.escaped.size);
    out.variables = new Map<EffectBinding, Origins>(state.variables);
    out.heap = new Map<EffectRoot, Slots>(state.heap);
    out.escaped = new Set<AccessPath>(state.escaped);
    state.heap.forEach(slots => this.sharedSlots.add(slots));
    return out;
  }

  private replace(state: State, replacement: State): void {
    state.reachable = replacement.reachable;
    state.variables = replacement.variables;
    state.heap = replacement.heap;
    state.escaped = replacement.escaped;
  }

  private union(left: Origins, right: Origins, at: EffectSite): Origins {
    if (left === right || right.size === 0) return left;
    if (left.size === 0) return right;
    this.charge(at, right.size);
    for (const path of right) {
      if (!left.has(path)) {
        this.charge(at, left.size + right.size);
        const out = new Set<AccessPath>(left);
        right.forEach(value => out.add(value));
        return out;
      }
    }
    return left;
  }

  // Returns whether the target gained facts, allowing loops to stop without
  // a separate recursive equality walk. The predecessor is never mutated.
  private join(target: State, predecessor: State, at: EffectSite): boolean {
    if (!predecessor.reachable) return false;
    if (!target.reachable) {
      this.replace(target, this.fork(predecessor, at));
      return true;
    }
    let changed = false;
    this.charge(at, 1 + predecessor.escaped.size + target.variables.size + predecessor.variables.size
      + target.heap.size + predecessor.heap.size);
    predecessor.escaped.forEach(path => {
      if (!target.escaped.has(path)) {
        target.escaped.add(path);
        changed = true;
      }
    });
    for (const entry of target.variables.entries()) {
      const other = predecessor.variables.get(entry[0]);
      const values = this.union(entry[1], other === undefined ? new Set<AccessPath>([this.bindingPath(entry[0])])
        : other, at);
      if (values !== entry[1]) {
        target.variables.set(entry[0], values);
        changed = true;
      }
    }
    for (const entry of predecessor.variables.entries()) {
      if (!target.variables.has(entry[0])) {
        target.variables.set(entry[0], this.union(new Set<AccessPath>([this.bindingPath(entry[0])]), entry[1], at));
        changed = true;
      }
    }
    for (const entry of target.heap.entries()) {
      if (this.joinSlots(target, entry[0], entry[1], predecessor.heap.get(entry[0]), at)) changed = true;
    }
    for (const entry of predecessor.heap.entries()) {
      if (!target.heap.has(entry[0]) && this.joinSlots(target, entry[0], undefined, entry[1], at)) changed = true;
    }
    return changed;
  }

  private joinSlots(state: State, root: EffectRoot, left: Slots | undefined, right: Slots | undefined,
                    at: EffectSite): boolean {
    if (left === right) return false;
    let changed = false;
    const fresh = root instanceof AllocationRoot;
    // An absent slot on a borrowed root retains its own path; a slot on an
    // allocation absent on one branch contributes no borrowed origin.
    if (left !== undefined) {
      this.charge(at, left.size);
      for (const entry of left.entries()) {
        const other = right === undefined ? undefined : right.get(entry[0]);
        const values = this.union(entry[1], other === undefined ? this.absent(entry[0], fresh) : other, at);
        if (values !== entry[1]) {
          this.writableSlots(state, root, at).set(entry[0], values);
          changed = true;
        }
      }
    }
    if (right !== undefined) {
      this.charge(at, right.size);
      for (const entry of right.entries()) {
        if (left === undefined || !left.has(entry[0])) {
          this.writableSlots(state, root, at).set(entry[0], this.union(this.absent(entry[0], fresh), entry[1], at));
          changed = true;
        }
      }
    }
    return changed;
  }

  private absent(slot: AccessPath, fresh: boolean): Origins {
    return fresh ? new Set<AccessPath>() : new Set<AccessPath>([slot]);
  }

  private writableSlots(state: State, root: EffectRoot, at: EffectSite): Slots {
    let slots = state.heap.get(root);
    if (slots === undefined) {
      slots = new Map<AccessPath, Origins>();
      state.heap.set(root, slots);
    } else if (this.sharedSlots.has(slots)) {
      this.charge(at, slots.size);
      slots = new Map<AccessPath, Origins>(slots);
      state.heap.set(root, slots);
    }
    return slots;
  }

  private bindingPath(binding: EffectBinding): AccessPath {
    let path = this.roots.get(binding);
    if (path === undefined) {
      path = new AccessPath(binding, []);
      this.roots.set(binding, path);
    }
    return path;
  }

  private key(name: string): KeyStep {
    let step = this.keys.get(name);
    if (step === undefined) {
      step = new KeyStep(name);
      this.keys.set(name, step);
    }
    return step;
  }

  private allocation(site: AllocationSite): AccessPath {
    let context = this.allocations;
    for (const call of this.context) {
      let child = context.calls.get(call);
      if (child === undefined) {
        child = new Allocations();
        context.calls.set(call, child);
      }
      context = child;
    }
    let path = context.sites.get(site);
    if (path === undefined) {
      path = new AccessPath(new AllocationRoot(site, this.context), []);
      context.sites.set(site, path);
    }
    return path;
  }

  private step(origins: Origins, field: PathStep, at: EffectSite): Set<AccessPath> {
    const out = new Set<AccessPath>();
    for (const path of origins) {
      this.charge(at);
      if (path.fields.length >= PATH_LIMIT) {
        this.unknown(at, UnknownKind.ANALYSIS_LIMIT);
        continue;
      }
      let fields = this.steps.get(path);
      if (fields === undefined) {
        fields = new Map<PathStep, AccessPath>();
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

  private escape(at: EffectSite, origins: Origins, state: State): void {
    // Set iteration visits additions in insertion order. Follow heap stores
    // under this path; the slice does not construct/capture closures.
    this.charge(at, origins.size);
    const reachable = new Set<AccessPath>(origins);
    for (const path of reachable) {
      this.charge(at);
      this.escapes.add(path);
      state.escaped.add(path);
      const slots = state.heap.get(path.root);
      if (slots === undefined) continue;
      for (const entry of slots.entries()) {
        this.charge(at);
        if (!contains(path, entry[0])) continue;
        const values = entry[1];
        this.charge(at, values.size);
        values.forEach(value => reachable.add(value));
      }
    }
  }

  private store(at: EffectSite, slot: AccessPath, values: Origins, state: State): void {
    if (slot.fields.length === 0) {
      const root = slot.root;
      if (!(root instanceof AllocationRoot)) state.variables.set(root, values);
      return;
    }
    this.storeField(at, slot, values, state, false);
  }

  private storeField(at: EffectSite, slot: AccessPath, values: Origins, state: State, initialize: boolean): void {
    const slots = this.writableSlots(state, slot.root, at);
    const prior = slots.get(slot);
    this.charge(at);
    slots.set(slot, this.union(prior === undefined ? this.absent(slot, initialize) : prior, values, at));
    if (values.size === 0) return;
    // An escape of a sibling or a deeper path does not expose this store.
    if (!(slot.root instanceof AllocationRoot)) {
      this.escape(at, values, state);
      return;
    }
    for (const prefix of state.escaped) {
      this.charge(at);
      if (contains(prefix, slot)) {
        this.escape(at, values, state);
        return;
      }
    }
  }

  private dereference(paths: Origins, at: EffectSite, state: State): Origins {
    const out = new Set<AccessPath>();
    for (const path of paths) {
      this.charge(at);
      const slots = state.heap.get(path.root);
      const value = slots === undefined ? undefined : slots.get(path);
      if (value === undefined) out.add(path);
      if (slots === undefined) continue;
      for (const entry of slots.entries()) {
        this.charge(at);
        if (entry[0].fields.length !== path.fields.length || !contains(path, entry[0])) continue;
        this.charge(at, entry[1].size);
        entry[1].forEach(origin => out.add(origin));
      }
    }
    return out;
  }

  private declaration(symbol: Symbol | null): EffectBinding | null {
    if (symbol === null) return null;
    const declared = this.declarations.get(symbol);
    if (declared !== undefined) return declared;
    return symbol instanceof FunctionSymbol ? symbol.declaration : null;
  }

  private invoke(fn: FunctionDeclaration, args: Origins[], state: State, callDepth: number,
                 walkDepth: number): Origins {
    const empty = new Set<AccessPath>();
    if (!this.admit(fn, walkDepth)) return empty;
    if (fn.isExternal) {
      this.unknown(fn, UnknownKind.UNRESOLVED_CALL);
      args.forEach(arg => this.escape(fn, arg, state));
      return empty;
    }
    if (callDepth >= CALL_LIMIT || this.active.has(fn)) {
      this.unknown(fn, UnknownKind.ANALYSIS_LIMIT);
      args.forEach(arg => this.escape(fn, arg, state));
      return empty;
    }
    const symbol = this.checks.selections.declarations.get(fn);
    if (!this.topLevel.has(fn) || fn.isAsync || !(symbol instanceof FunctionSymbol)) {
      this.unknown(fn, UnknownKind.UNSUPPORTED);
      args.forEach(arg => this.escape(fn, arg, state));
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
      this.store(parameter, slot, values, state);
      this.alias(parameter, slot, values);
    }
    const returned = new Returns();
    this.statement(fn.body, state, returned, null, callDepth, walkDepth + 1);
    this.active.delete(fn);
    if (symbol.funcType.returnType instanceof TypeNever) {
      state.reachable = false;
      return empty;
    }
    this.join(state, returned.state, fn);
    return returned.values;
  }

  private statement(node: StatementNode, state: State, returned: Returns, exits: LoopExits | null,
                    callDepth: number, walkDepth: number): void {
    if (!state.reachable) return;
    if (!this.admit(node, walkDepth)) {
      this.join(returned.state, state, node);
      return;
    }
    const depth = walkDepth + 1;
    if (node instanceof Block) {
      for (const child of node.statements) {
        this.statement(child, state, returned, exits, callDepth, depth);
        if (!state.reachable) break;
      }
    } else if (node instanceof ExpressionStatement) {
      this.expression(node.expr, state, callDepth, depth);
    } else if (node instanceof ReturnStatement) {
      const values = node.expr === null ? new Set<AccessPath>() : this.expression(node.expr, state, callDepth, depth);
      if (!state.reachable) return;
      this.charge(node, values.size);
      values.forEach(path => returned.values.add(path));
      if (callDepth === 0) {
        values.forEach(path => this.returns.add(path));
        this.escape(node, values, state);
      }
      this.join(returned.state, state, node);
      state.reachable = false;
    } else if (node instanceof ThrowStatement) {
      const values = this.expression(node.expr, state, callDepth, depth);
      this.escape(node, values, state);
      state.reachable = false;
    } else if (node instanceof VariableDeclaration) {
      const values = node.initializer === null ? new Set<AccessPath>()
        : this.expression(node.initializer, state, callDepth, depth);
      if (!state.reachable) return;
      if (!this.checks.selections.declarations.has(node)) {
        this.unknown(node, UnknownKind.UNRESOLVED_TYPE);
      } else {
        const slot = this.bindingPath(node);
        this.store(node, slot, values, state);
        this.alias(node, slot, values);
      }
    } else if (node instanceof IfStatement) {
      this.expression(node.condition, state, callDepth, depth);
      if (!state.reachable) return;
      const alternate = this.fork(state, node);
      this.statement(node.thenBlock, state, returned, exits, callDepth, depth);
      if (node.elseBranch !== null) {
        this.statement(node.elseBranch.value, alternate, returned, exits, callDepth, depth);
      }
      this.join(state, alternate, node);
    } else if (node instanceof ForOfStatement) {
      const items = this.expression(node.iterable, state, callDepth, depth);
      if (!state.reachable) return;
      const type = this.checks.typeMap.get(node.iterable);
      if (!(type instanceof TypeArray) && !(type instanceof TypeString)) {
        this.unknown(node, UnknownKind.UNSUPPORTED);
        return;
      }
      if (!this.checks.selections.declarations.has(node)) this.unknown(node, UnknownKind.UNRESOLVED_TYPE);
      const elements = this.step(items, ElementStep.INSTANCE, node);
      elements.forEach(path => this.reads.add(path));
      this.loop(node, state, returned, elements, callDepth, depth);
    } else if (node instanceof WhileStatement || node instanceof ForStatement) {
      if (node instanceof ForStatement && node.initializer !== null) {
        this.statement(node.initializer, state, returned, exits, callDepth, depth);
      }
      if (state.reachable) this.loop(node, state, returned, new Set<AccessPath>(), callDepth, depth);
    } else if (node instanceof BreakStatement || node instanceof ContinueStatement) {
      if (exits === null) this.unknown(node, UnknownKind.UNSUPPORTED);
      else this.join(node instanceof BreakStatement ? exits.breaks : exits.continues, state, node);
      state.reachable = false;
    } else {
      // For example, an unmodeled try/catch may return before a later throw.
      // Report the missing effects without treating that throw as the only exit.
      this.unknown(node, UnknownKind.UNSUPPORTED);
      this.join(returned.state, state, node);
    }
  }

  private loop(node: ForOfStatement | WhileStatement | ForStatement, state: State, returned: Returns,
               elements: Origins, callDepth: number, walkDepth: number): void {
    const condition = node instanceof ForOfStatement ? null : node.condition;
    const canFinish = node instanceof ForOfStatement || (condition !== null && !this.literalTrue(condition));
    const head = this.fork(state, node);
    const after = new State(false);
    for (let pass = 0; pass < LOOP_LIMIT; pass++) {
      const iteration = this.fork(head, node);
      if (condition !== null) this.expression(condition, iteration, callDepth, walkDepth);
      if (canFinish) this.join(after, iteration, node);
      if (!iteration.reachable) {
        this.replace(state, after);
        return;
      }
      if (node instanceof ForOfStatement) {
        iteration.variables.set(node, this.dereference(elements, node, iteration));
      }
      const exits = new LoopExits();
      this.statement(node.body, iteration, returned, exits, callDepth, walkDepth);
      this.join(after, exits.breaks, node);
      this.join(iteration, exits.continues, node);
      if (node instanceof ForStatement && node.update !== null && iteration.reachable) {
        this.expression(node.update, iteration, callDepth, walkDepth);
      }
      if (!this.join(head, iteration, node)) {
        this.replace(state, after);
        return;
      }
    }
    this.unknown(node, UnknownKind.ANALYSIS_LIMIT);
    this.join(after, head, node);
    this.replace(state, after);
  }

  private literalTrue(node: ExpressionNode): boolean {
    if (!(node instanceof LiteralExpr)) return false;
    const value = node.value;
    return value instanceof BooleanLiteral && value.value;
  }

  private storage(node: ExpressionNode, state: State, callDepth: number, walkDepth: number): Set<AccessPath> {
    if (node instanceof IdentifierExpr) {
      const binding = this.declaration(this.checks.identifierSymbol(node));
      if (binding !== null) return new Set<AccessPath>([this.bindingPath(binding)]);
      this.unknown(node, UnknownKind.UNRESOLVED_TYPE);
    } else if (node instanceof MemberAccessExpr) {
      const receiver = this.expression(node.obj, state, callDepth, walkDepth + 1);
      if (!state.reachable) {
        this.unknown(node, UnknownKind.UNSUPPORTED);
        return new Set<AccessPath>();
      }
      const field = this.checks.selections.members.get(node);
      if (field instanceof ClassField && this.localFields.has(field)) return this.step(receiver, field, node);
      const receiverType = this.checks.typeMap.get(node.obj);
      if (node.field === 'length' && (receiverType instanceof TypeString || receiverType instanceof TypeArray)) {
        return this.step(receiver, this.key(node.field), node);
      }
      this.unknown(node, UnknownKind.UNSUPPORTED);
    } else if (node instanceof IndexExpr) {
      const receiver = this.expression(node.array, state, callDepth, walkDepth + 1);
      this.expression(node.index, state, callDepth, walkDepth + 1);
      // The JVM still derives slots from the receiver after an abrupt index.
      // Keep the cutoff without presenting those missing effects as complete.
      if (!state.reachable) {
        this.unknown(node, UnknownKind.UNSUPPORTED);
        return new Set<AccessPath>();
      }
      if (this.checks.typeMap.get(node.array) instanceof TypeArray) return this.step(receiver, ElementStep.INSTANCE, node);
      this.unknown(node, UnknownKind.UNSUPPORTED);
    } else {
      this.unknown(node, UnknownKind.UNSUPPORTED);
    }
    return new Set<AccessPath>();
  }

  private expression(node: ExpressionNode, state: State, callDepth: number, walkDepth: number): Origins {
    if (!state.reachable || !this.admit(node, walkDepth)) return new Set<AccessPath>();
    const type = this.checks.typeMap.get(node);
    if (type === undefined || type instanceof TypeErrorType) this.unknown(node, UnknownKind.UNRESOLVED_TYPE);
    const values = this.origins(node, state, callDepth, walkDepth);
    if (type instanceof TypeNever) state.reachable = false;
    if (!state.reachable) return new Set<AccessPath>();
    if (type instanceof TypeArray || type instanceof TypeClass || type instanceof TypeFunc
        || type instanceof TypeNullable || type instanceof TypeTable || type instanceof TypeUnknown) {
      values.forEach(slot => this.alias(node, slot, values));
    }
    return values;
  }

  private origins(node: ExpressionNode, state: State, callDepth: number, walkDepth: number): Origins {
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
      const values = state.variables.get(binding);
      return values === undefined ? new Set<AccessPath>([slot]) : values;
    }
    if (node instanceof MemberAccessExpr || node instanceof IndexExpr) {
      const slots = this.storage(node, state, callDepth, walkDepth);
      slots.forEach(slot => this.reads.add(slot));
      return this.dereference(slots, node, state);
    }
    if (node instanceof ObjectLiteralExpr) return this.objectLiteral(node, state, callDepth, walkDepth);
    if (node instanceof ArrayLiteralExpr) return this.arrayLiteral(node, state, callDepth, walkDepth);
    if (node instanceof AssertionExpr) {
      if (!this.checks.selections.resolvedAnnotations.has(node.target)) {
        this.unknown(node, UnknownKind.UNRESOLVED_TYPE);
      }
      const value = this.expression(node.value, state, callDepth, walkDepth + 1);
      if (!state.reachable) this.unknown(node, UnknownKind.UNSUPPORTED);
      // A checked assertion may throw. With no modeled handler, its normal
      // result retains the operand's origins, even across a type change.
      return value;
    }
    if (node instanceof ConditionalExpr) {
      this.expression(node.condition, state, callDepth, walkDepth + 1);
      if (!state.reachable) return empty;
      const alternate = this.fork(state, node);
      const left = this.expression(node.consequent, state, callDepth, walkDepth + 1);
      const right = this.expression(node.alternate, alternate, callDepth, walkDepth + 1);
      this.join(state, alternate, node);
      return this.union(left, right, node);
    }
    if (node instanceof BinaryExpr) {
      const left = this.expression(node.left, state, callDepth, walkDepth + 1);
      const shortCircuit = node.op === BinaryOp.AND || node.op === BinaryOp.OR || node.op === BinaryOp.COALESCE;
      if (shortCircuit && state.reachable) {
        const branch = this.fork(state, node);
        const right = this.expression(node.right, branch, callDepth, walkDepth + 1);
        this.join(state, branch, node);
        return node.op === BinaryOp.COALESCE ? this.union(left, right, node) : empty;
      }
      this.expression(node.right, state, callDepth, walkDepth + 1);
      if (!state.reachable || !eager(node.op) || !scalar(this.checks.typeMap.get(node.left))
          || !scalar(this.checks.typeMap.get(node.right))) {
        this.unknown(node, UnknownKind.UNSUPPORTED);
      }
      return empty;
    }
    if (node instanceof UnaryExpr) {
      this.expression(node.expr, state, callDepth, walkDepth + 1);
      const operand = this.checks.typeMap.get(node.expr);
      if (!state.reachable || !(node.op === UnaryOp.NEG && operand instanceof TypeNumber)
          && !(node.op === UnaryOp.NOT && operand instanceof TypeBoolean)) {
        this.unknown(node, UnknownKind.UNSUPPORTED);
      }
      return empty;
    }
    if (node instanceof AssignmentExpr) {
      if (node.operator !== AssignmentOperator.ASSIGN) this.unknown(node, UnknownKind.UNSUPPORTED);
      const slots = this.storage(node.target, state, callDepth, walkDepth + 1);
      if (!state.reachable) {
        this.unknown(node, UnknownKind.UNSUPPORTED);
        return empty;
      }
      const value = this.expression(node.value, state, callDepth, walkDepth + 1);
      if (!state.reachable) {
        this.unknown(node, UnknownKind.UNSUPPORTED);
        return empty;
      }
      if (node.operator !== AssignmentOperator.ASSIGN) return empty;
      for (const slot of slots) {
        this.charge(node);
        this.writes.add(slot);
        this.store(node, slot, value, state);
        this.alias(node, slot, value);
      }
      return value;
    }
    if (node instanceof CallExpr) return this.call(node, state, callDepth, walkDepth);
    this.unknown(node, UnknownKind.UNSUPPORTED);
    return empty;
  }

  private arrayLiteral(node: ArrayLiteralExpr, state: State, callDepth: number, walkDepth: number): Origins {
    const empty = new Set<AccessPath>();
    const roots = new Set<AccessPath>([this.allocation(node)]);
    let items: Origins = empty;
    for (const element of node.elements) {
      const values = this.expression(element, state, callDepth, walkDepth + 1);
      if (!state.reachable) {
        this.unknown(node, UnknownKind.UNSUPPORTED);
        return empty;
      }
      items = this.union(items, values, node);
    }
    for (const slot of this.step(roots, ElementStep.INSTANCE, node)) {
      this.storeField(node, slot, items, state, true);
      this.alias(node, slot, items);
    }
    return roots;
  }

  private objectLiteral(node: ObjectLiteralExpr, state: State, callDepth: number, walkDepth: number): Origins {
    const empty = new Set<AccessPath>();
    const declaration = this.checks.constructedClassDecls.get(node);
    if (!(this.checks.typeMap.get(node) instanceof TypeClass)
        || declaration === undefined || !this.localClasses.has(declaration)) {
      this.unknown(node, UnknownKind.UNSUPPORTED);
      return empty;
    }
    const roots = new Set<AccessPath>([this.allocation(node)]);
    for (const property of node.properties) {
      if (!this.admit(property, walkDepth + 1)) return empty;
      const field = this.checks.selections.properties.get(property);
      if (property.key !== null || field === undefined || !this.localFields.has(field)) {
        this.unknown(property, UnknownKind.UNSUPPORTED);
        return empty;
      }
      const values = this.expression(property.value, state, callDepth, walkDepth + 1);
      if (!state.reachable) {
        this.unknown(node, UnknownKind.UNSUPPORTED);
        return empty;
      }
      for (const slot of this.step(roots, field, property)) {
        this.storeField(property, slot, values, state, true);
        this.alias(property, slot, values);
      }
    }
    return roots;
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

  private scalarIntrinsic(op: IntrinsicOperation): boolean {
    // Explicit subset of the JVM's scalar memory classification. A retained
    // call fact still does not establish determinism (for example Date.now).
    return op === IntrinsicOperation.DATE_NOW || op === IntrinsicOperation.STRING_CONVERT
      || op === IntrinsicOperation.NUMBER_IS_FINITE || op === IntrinsicOperation.NUMBER_IS_NAN
      || op === IntrinsicOperation.MATH_FLOOR || op === IntrinsicOperation.MATH_CEIL
      || op === IntrinsicOperation.MATH_ROUND || op === IntrinsicOperation.MATH_ABS
      || op === IntrinsicOperation.MATH_SQRT || op === IntrinsicOperation.MATH_MIN
      || op === IntrinsicOperation.MATH_MAX || op === IntrinsicOperation.MATH_POW;
  }

  private stringMethod(op: IntrinsicOperation): boolean {
    return op === IntrinsicOperation.STRING_SUBSTRING || op === IntrinsicOperation.STRING_STARTS_WITH
      || op === IntrinsicOperation.STRING_ENDS_WITH;
  }

  private stringMethodCallee(node: MemberAccessExpr, state: State, callDepth: number, walkDepth: number): Origins {
    if (!this.admit(node, walkDepth)) return new Set<AccessPath>();
    const receiver = this.expression(node.obj, state, callDepth, walkDepth + 1);
    if (!state.reachable) {
      this.unknown(node, UnknownKind.UNSUPPORTED);
      return new Set<AccessPath>();
    }
    const slots = this.step(receiver, this.key(node.field), node);
    slots.forEach(slot => this.reads.add(slot));
    const values = this.dereference(slots, node, state);
    values.forEach(slot => this.alias(node, slot, values));
    return values;
  }

  private call(node: CallExpr, state: State, callDepth: number, walkDepth: number): Origins {
    const target = this.callTarget(node);
    const empty = new Set<AccessPath>();
    const operation = target.intrinsic;
    const stringMember = operation !== null && this.stringMethod(operation)
      && node.callee instanceof MemberAccessExpr ? node.callee : null;
    // Checker-selected namespaces and direct conversions are not source
    // storage. Receiver methods still read the receiver and its member.
    let callee: Origins = empty;
    if (stringMember !== null) {
      callee = this.stringMethodCallee(stringMember, state, callDepth, walkDepth + 1);
    } else if (operation === null || !this.scalarIntrinsic(operation)) {
      callee = this.expression(node.callee, state, callDepth, walkDepth + 1);
    }
    // The JVM records the enclosing call before evaluating its operands.
    // Keep the abrupt cutoff but mark the enclosing expression partial.
    if (!state.reachable) {
      this.unknown(node, UnknownKind.UNSUPPORTED);
      return empty;
    }
    const args: Origins[] = [];
    for (const arg of node.args) {
      args.push(this.expression(arg, state, callDepth, walkDepth + 1));
      if (!state.reachable) {
        this.unknown(node, UnknownKind.UNSUPPORTED);
        return empty;
      }
    }
    this.calls.add(target);
    if (operation !== null && (stringMember !== null || this.scalarIntrinsic(operation))) return empty;
    if (target.dispatch === Dispatch.INTRINSIC) {
      this.unknown(node, UnknownKind.UNSUPPORTED);
    } else if (target.dispatch === Dispatch.STATIC) {
      const declaration = target.candidates[0];
      if (declaration instanceof FunctionDeclaration && !declaration.isExternal && this.topLevel.has(declaration)) {
        this.context.push(node);
        try {
          return this.invoke(declaration, args, state, callDepth + 1, walkDepth + 1);
        } finally {
          this.context.pop();
        }
      }
      this.unknown(node, UnknownKind.UNSUPPORTED);
      this.unknown(node, UnknownKind.UNRESOLVED_CALL);
    } else {
      // A selected field/variable is a storage target, not a proof of the
      // executable callee. Origin-derived candidates remain unsupported.
      for (const path of callee) {
        this.charge(node);
        if (path.fields.length === 0 && path.root instanceof FunctionDeclaration) {
          this.unknown(node, UnknownKind.UNSUPPORTED);
        }
      }
      this.unknown(node, UnknownKind.UNRESOLVED_CALL);
    }
    args.forEach(arg => this.escape(node, arg, state));
    this.escape(node, callee, state);
    return empty;
  }
}
