// Forward flow facts owned by declaration identity, matching deal.checker.NullNarrowing.
import {
  ExpressionNode, IdentifierExpr, UnaryExpr, BinaryExpr, LiteralExpr, NullLiteral,
  StringLiteral, ClassField, BinaryOp, UnaryOp
} from '../ast/nodes';
import {
  DealType, TypeNull, TypeUndefined, TypeUnknown, TypeBoolean, TypeNumber,
  TypeString, TypeNullable, Types
} from '../types/types';
import { Symbol, VariableSymbol } from './symbols';
import { DiagnosticRange } from '../diagnostics/range';

export class FlowSubject {
  readonly binding: Symbol | null;
  readonly field: Symbol | ClassField | string | number | null;

  constructor(binding: Symbol | null, field: Symbol | ClassField | string | number | null) {
    this.binding = binding;
    this.field = field;
  }

  equals(other: FlowSubject): boolean {
    return this.binding === other.binding && this.field === other.field;
  }
}

export class PropertyEpoch {}

export class LostBindingRefinement {
  readonly previous: DealType;
  readonly range: DiagnosticRange;
  readonly operation: string;

  constructor(previous: DealType, range: DiagnosticRange, operation: string) {
    this.previous = previous;
    this.range = range;
    this.operation = operation;
  }
}

class FlowFact {
  readonly subject: FlowSubject;
  readonly type: DealType;

  constructor(subject: FlowSubject, type: DealType) {
    this.subject = subject;
    this.type = type;
  }
}

class LostFact {
  readonly subject: FlowSubject;
  readonly loss: LostBindingRefinement;

  constructor(subject: FlowSubject, loss: LostBindingRefinement) {
    this.subject = subject;
    this.loss = loss;
  }
}

class GuardAlias {
  readonly whenTrue: FlowFact[];
  readonly whenFalse: FlowFact[];

  constructor(whenTrue: FlowFact[], whenFalse: FlowFact[]) {
    this.whenTrue = whenTrue;
    this.whenFalse = whenFalse;
  }
}

export class NullNarrowing {
  private narrowed: FlowFact[] = [];
  private lost: LostFact[] = [];
  private aliases: Map<Symbol, GuardAlias> = new Map<Symbol, GuardAlias>();
  private assigned: Set<Symbol> = new Set<Symbol>();
  private revision: PropertyEpoch = new PropertyEpoch();

  propertyEpoch(): PropertyEpoch {
    return this.revision;
  }

  markAssigned(binding: Symbol): void {
    this.assigned.add(binding);
  }

  isAssigned(binding: Symbol): boolean {
    return this.assigned.has(binding);
  }

  functionBranch(): NullNarrowing {
    const result = new NullNarrowing();
    result.assigned = new Set<Symbol>(this.assigned);
    return result;
  }

  branch(): NullNarrowing {
    const copy = new NullNarrowing();
    copy.narrowed = this.narrowed.slice();
    copy.lost = this.lost.slice();
    copy.aliases = new Map<Symbol, GuardAlias>(this.aliases);
    copy.assigned = new Set<Symbol>(this.assigned);
    copy.revision = this.revision;
    return copy;
  }

  emptyBranch(): NullNarrowing {
    const result = this.branch();
    result.narrowed = [];
    result.aliases.clear();
    result.lost = [];
    return result;
  }

  aliasSubjects(binding: Symbol | null): FlowSubject[] {
    const alias = binding === null ? undefined : this.aliases.get(binding);
    const subjects: FlowSubject[] = [];
    if (alias !== undefined) {
      for (const fact of alias.whenTrue.concat(alias.whenFalse)) {
        if (!subjects.some((subject: FlowSubject): boolean => subject.equals(fact.subject))) {
          subjects.push(fact.subject);
        }
      }
    }
    return subjects;
  }

  storeAlias(binding: Symbol, whenTrue: NullNarrowing, whenFalse: NullNarrowing,
             subjects: FlowSubject[]): void {
    const yes: FlowFact[] = [];
    const no: FlowFact[] = [];
    for (const subject of subjects) {
      const trueType = whenTrue.getNarrowedType(subject);
      const falseType = whenFalse.getNarrowedType(subject);
      if (trueType !== null) yes.push(new FlowFact(subject, trueType));
      if (falseType !== null) no.push(new FlowFact(subject, falseType));
    }
    this.aliases.set(binding, new GuardAlias(yes, no));
  }

  applyAlias(binding: Symbol | null, matching: boolean): void {
    const alias = binding === null ? undefined : this.aliases.get(binding);
    if (alias !== undefined) {
      for (const fact of matching ? alias.whenTrue : alias.whenFalse) {
        // Applying an alias copies facts, not diagnostic evidence.
        this.narrowed = this.narrowed.filter((entry: FlowFact): boolean => !entry.subject.equals(fact.subject));
        this.narrowed.push(fact);
      }
    }
  }

  private invalidateAliases(affected: (subject: FlowSubject) => boolean): void {
    this.aliases.forEach((alias: GuardAlias, binding: Symbol) => {
      this.aliases.set(binding, new GuardAlias(
        alias.whenTrue.filter((fact: FlowFact): boolean => !affected(fact.subject)),
        alias.whenFalse.filter((fact: FlowFact): boolean => !affected(fact.subject))));
    });
  }

  onCondition(cond: ExpressionNode, enterTrueBranch: boolean,
              resolveSubject: (expression: ExpressionNode) => FlowSubject | null,
              declaredTypeOf: (expression: ExpressionNode) => DealType | null): void {
    if (cond instanceof UnaryExpr && cond.op === UnaryOp.NOT) {
      this.onCondition(cond.expr, !enterTrueBranch, resolveSubject, declaredTypeOf);
      return;
    }
    if (!(cond instanceof BinaryExpr) || (cond.op !== BinaryOp.EQ && cond.op !== BinaryOp.NEQ)) return;
    const matching = (cond.op === BinaryOp.EQ) === enterTrueBranch;
    let subject = cond.left;
    let singleton = cond.right;
    if (NullNarrowing.isNullish(subject)) {
      const swap = subject; subject = singleton; singleton = swap;
    }
    if (NullNarrowing.isNullish(singleton)) {
      const key = resolveSubject(subject);
      if (key === null || !(key.binding instanceof VariableSymbol)) return;
      let current = this.getNarrowedType(key) ?? declaredTypeOf(subject);
      const isUndefined = singleton instanceof IdentifierExpr;
      if (isUndefined ? current instanceof TypeUndefined : current instanceof TypeNull) {
        current = declaredTypeOf(subject);
      }
      if (matching) {
        this.narrow(key, isUndefined ? TypeUndefined.INSTANCE : TypeNull.INSTANCE);
      } else if (current instanceof TypeNullable) {
        if (isUndefined && current.inner instanceof TypeUndefined && current.admitsNull) {
          this.narrow(key, TypeNull.INSTANCE);
        } else {
          const nullFlag = current.admitsNull && isUndefined;
          const undefinedFlag = current.admitsUndefined && !isUndefined;
          this.narrow(key, !nullFlag && !undefinedFlag ? current.inner
            : new TypeNullable(current.inner, nullFlag, undefinedFlag));
        }
      }
      return;
    }
    if (singleton instanceof UnaryExpr && singleton.op === UnaryOp.TYPEOF) {
      const swap = subject; subject = singleton; singleton = swap;
    }
    if (subject instanceof UnaryExpr && subject.op === UnaryOp.TYPEOF
        && singleton instanceof LiteralExpr && singleton.value instanceof StringLiteral) {
      const key = resolveSubject(subject.expr);
      if (key === null) return;
      const current = this.getNarrowedType(key) ?? declaredTypeOf(subject.expr);
      const text = singleton.value.value;
      const type = text === 'undefined' ? TypeUndefined.INSTANCE : text === 'boolean' ? TypeBoolean.INSTANCE
        : text === 'number' ? TypeNumber.INSTANCE : text === 'string' ? TypeString.INSTANCE : null;
      if (type === null || current === null) return;
      if (current instanceof TypeUnknown) {
        if (matching) this.narrow(key, type);
      } else if (current instanceof TypeNullable) {
        if (type instanceof TypeUndefined) {
          if (current.admitsUndefined || current.inner instanceof TypeUndefined) {
            if (matching) this.narrow(key, type);
            else if (current.inner instanceof TypeUndefined) this.narrow(key, TypeNull.INSTANCE);
            else this.narrow(key, current.admitsNull
              ? Types.withNullish(current.inner, false, false) : current.inner);
          }
        } else if (Types.equals(current.inner, type)) {
          if (matching) this.narrow(key, type);
          else if (current.admitsNull && current.admitsUndefined) this.narrow(key, Types.optionalRead(TypeNull.INSTANCE));
          else if (current.admitsNull) this.narrow(key, TypeNull.INSTANCE);
          else if (current.admitsUndefined) this.narrow(key, TypeUndefined.INSTANCE);
        }
      }
    }
  }

  private static isNullish(expression: ExpressionNode): boolean {
    return expression instanceof LiteralExpr && expression.value instanceof NullLiteral
      || expression instanceof IdentifierExpr && expression.name === 'undefined';
  }

  narrow(subject: FlowSubject | null, type: DealType): void {
    if (subject !== null && subject.binding instanceof VariableSymbol) {
      this.narrowed = this.narrowed.filter((fact: FlowFact): boolean => !fact.subject.equals(subject));
      this.narrowed.push(new FlowFact(subject, type));
      this.lost = this.lost.filter((fact: LostFact): boolean => !fact.subject.equals(subject));
    }
  }

  getNarrowedType(subject: FlowSubject): DealType | null {
    const fact = this.narrowed.find((entry: FlowFact): boolean => entry.subject.equals(subject));
    return fact === undefined ? null : fact.type;
  }

  lostRefinement(subject: FlowSubject): LostBindingRefinement | undefined {
    return this.lost.find((entry: LostFact): boolean => entry.subject.equals(subject))?.loss;
  }

  onAssignment(binding: Symbol | null): void {
    this.invalidate(binding);
  }

  discardRefinement(binding: Symbol): void {
    this.narrowed = this.narrowed.filter((fact: FlowFact): boolean => fact.subject.binding !== binding);
    this.invalidateAliases((subject: FlowSubject): boolean => subject.binding === binding);
  }

  invalidate(binding: Symbol | null): void {
    if (binding !== null) this.aliases.delete(binding);
    this.invalidateAliases((subject: FlowSubject): boolean => subject.binding === binding);
    this.narrowed = this.narrowed.filter((fact: FlowFact): boolean => fact.subject.binding !== binding);
    this.lost = this.lost.filter((fact: LostFact): boolean => fact.subject.binding !== binding);
  }

  invalidateProperties(): void {
    this.invalidateAliases((subject: FlowSubject): boolean => subject.field !== null);
    this.narrowed = this.narrowed.filter((fact: FlowFact): boolean => fact.subject.field === null);
    this.lost = this.lost.filter((fact: LostFact): boolean => fact.subject.field === null);
    this.revision = new PropertyEpoch();
  }

  invalidateAtAssignment(binding: Symbol, range: DiagnosticRange): void {
    this.invalidateWithEvidence((subject: FlowSubject): boolean => subject.binding === binding, range, 'assignment');
  }

  invalidatePropertiesAt(range: DiagnosticRange, operation: string): void {
    this.invalidateWithEvidence((subject: FlowSubject): boolean => subject.field !== null, range, operation);
    this.revision = new PropertyEpoch();
  }

  private invalidateWithEvidence(affected: (subject: FlowSubject) => boolean,
                                 range: DiagnosticRange, operation: string): void {
    this.invalidateAliases(affected);
    this.lost = this.lost.filter((fact: LostFact): boolean => !affected(fact.subject));
    for (const fact of this.narrowed) {
      if (affected(fact.subject)) {
        this.lost.push(new LostFact(fact.subject, new LostBindingRefinement(fact.type, range, operation)));
      }
    }
    this.narrowed = this.narrowed.filter((fact: FlowFact): boolean => !affected(fact.subject));
  }

  invalidateAll(): void {
    this.aliases.clear();
    this.narrowed = [];
    this.lost = [];
    this.revision = new PropertyEpoch();
  }

  invalidateAtAwait(range: DiagnosticRange): void {
    this.aliases.clear();
    for (const fact of this.narrowed) {
      this.lost = this.lost.filter((entry: LostFact): boolean => !entry.subject.equals(fact.subject));
      this.lost.push(new LostFact(fact.subject, new LostBindingRefinement(fact.type, range, 'await')));
    }
    this.narrowed = [];
    this.revision = new PropertyEpoch();
  }

  merge(other: NullNarrowing): void {
    this.assigned.forEach((binding: Symbol) => { if (!other.assigned.has(binding)) this.assigned.delete(binding); });
    this.aliases.forEach((alias: GuardAlias, binding: Symbol) => {
      const incoming = other.aliases.get(binding);
      if (incoming === undefined) {
        this.aliases.delete(binding);
      } else {
        this.aliases.set(binding, new GuardAlias(
          alias.whenTrue.filter((fact: FlowFact): boolean => incoming.whenTrue.some((entry: FlowFact): boolean =>
            fact.subject.equals(entry.subject) && Types.equals(fact.type, entry.type))),
          alias.whenFalse.filter((fact: FlowFact): boolean => incoming.whenFalse.some((entry: FlowFact): boolean =>
            fact.subject.equals(entry.subject) && Types.equals(fact.type, entry.type)))));
      }
    });
    this.narrowed = this.narrowed.filter((fact: FlowFact): boolean =>
      Types.equals(fact.type, other.getNarrowedType(fact.subject)));
    this.lost = this.lost.filter((fact: LostFact): boolean => {
      const incoming = other.lostRefinement(fact.subject);
      return incoming !== undefined && incoming.operation === fact.loss.operation
        && Types.equals(incoming.previous, fact.loss.previous) && NullNarrowing.sameRange(incoming.range, fact.loss.range);
    });
    if (this.revision !== other.revision) this.revision = new PropertyEpoch();
  }

  private static sameRange(a: DiagnosticRange, b: DiagnosticRange): boolean {
    return a.file === b.file && a.startLine === b.startLine && a.startColumn === b.startColumn
      && a.endLine === b.endLine && a.endColumn === b.endColumn
      && a.startScalarOffset === b.startScalarOffset && a.endScalarOffset === b.endScalarOffset
      && a.scalarLength === b.scalarLength && a.origin === b.origin;
  }

  retainRefinements(allowed: NullNarrowing): void {
    this.merge(allowed);
  }
}
