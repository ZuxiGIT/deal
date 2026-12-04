// NullNarrowing — port of deal.checker.NullNarrowing: forward-flow null
// narrowing with shadow frames for block-local shadowing and branch merge.

import {
  ExpressionNode, IdentifierExpr, UnaryExpr, BinaryExpr, LiteralExpr, NullLiteral,
  StringLiteral
} from '../ast/nodes';
import {
  DealType, TypeNull, TypeUndefined, TypeUnknown, TypeBoolean, TypeNumber,
  TypeString, TypeNullable
} from '../types/types';
import { BinaryOp } from '../ast/nodes';
import { UnaryOp } from '../ast/nodes';
import { Types } from '../types/types';
import { Symbol } from './symbols';
import { DiagnosticRange } from '../diagnostics/range';

type DeclaredTypeResolver = (name: string) => DealType;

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

class NarrowingEntry {
  readonly key: string;
  readonly hiddenKey: string;
  readonly value: DealType | null;
  readonly lost: LostBindingRefinement | undefined;

  constructor(key: string, hiddenKey: string, value: DealType | null,
              lost: LostBindingRefinement | undefined) {
    this.key = key;
    this.hiddenKey = hiddenKey;
    this.value = value;
    this.lost = lost;
  }
}

export class NullNarrowing {
  private narrowed: Map<string, DealType> = new Map<string, DealType>();
  private lost: Map<string, LostBindingRefinement> = new Map<string, LostBindingRefinement>();

  lostRefinement(name: string): LostBindingRefinement | undefined {
    return this.lost.get(name);
  }

  invalidateAtAssignment(name: string, range: DiagnosticRange): void {
    const previous = this.narrowed.get(name);
    this.onAssignment(name);
    if (previous !== undefined) {
      this.lost.set(name, new LostBindingRefinement(previous, range, 'assignment'));
    }
  }

  invalidateAtAwait(range: DiagnosticRange): void {
    this.narrowed.forEach((type: DealType, name: string) => {
      this.lost.set(name, new LostBindingRefinement(type, range, 'await'));
    });
    this.narrowed.clear();
    this.invalidateProperties();
  }

  emptyBranch(): NullNarrowing {
    const result = this.branch();
    result.narrowed.clear();
    result.lost.clear();
    result.properties.clear();
    return result;
  }

  discardRefinement(name: string): void {
    this.narrowed.delete(name);
  }
  private shadowFrames: NarrowingEntry[][] = [];
  private shadowCounter: number = 0;
  private properties: Map<Symbol, Map<string, DealType>> = new Map<Symbol, Map<string, DealType>>();
  private propertyRevision: number = 0;

  propertyEpoch(): number {
    return this.propertyRevision;
  }

  narrowProperty(binding: Symbol, field: string, type: DealType): void {
    let fields = this.properties.get(binding);
    if (fields === undefined) {
      fields = new Map<string, DealType>();
      this.properties.set(binding, fields);
    }
    fields.set(field, type);
  }

  propertyType(binding: Symbol, field: string): DealType | undefined {
    return this.properties.get(binding)?.get(field);
  }

  invalidateProperties(): void {
    this.properties.clear();
    this.propertyRevision++;
  }

  branch(): NullNarrowing {
    const copy = new NullNarrowing();
    this.properties.forEach((fields: Map<string, DealType>, binding: Symbol) => {
      copy.properties.set(binding, new Map<string, DealType>(fields));
    });
    copy.propertyRevision = this.propertyRevision;
    copy.lost = new Map<string, LostBindingRefinement>(this.lost);
    this.narrowed.forEach((value, key) => {
      copy.narrowed.set(key, value);
    });
    for (let i = 0; i < this.shadowFrames.length; i++) {
      copy.shadowFrames.push(this.shadowFrames[i].slice());
    }
    return copy;
  }

  onIfCondition(cond: ExpressionNode, enterTrueBranch: boolean,
                declaredTypeOf: DeclaredTypeResolver): void {
    if (cond instanceof UnaryExpr) {
      const unary = cond as UnaryExpr;
      if (unary.op === UnaryOp.NOT) {
        this.onIfCondition(unary.expr, !enterTrueBranch, declaredTypeOf);
        return;
      }
    }
    if (cond instanceof BinaryExpr) {
      const bin = cond as BinaryExpr;
      if (bin.op === BinaryOp.EQ || bin.op === BinaryOp.NEQ) {
        const matching = (bin.op === BinaryOp.EQ) === enterTrueBranch;
        let subject = bin.left;
        let singleton = bin.right;
        if (NullNarrowing.isNullish(singleton)) {
          this.refineNullish(subject, singleton, matching, declaredTypeOf);
          return;
        }
        if (NullNarrowing.isNullish(subject)) {
          this.refineNullish(singleton, subject, matching, declaredTypeOf);
          return;
        }
        if (singleton instanceof UnaryExpr && (singleton as UnaryExpr).op === UnaryOp.TYPEOF) {
          const swap = subject;
          subject = singleton;
          singleton = swap;
        }
        if (matching && subject instanceof UnaryExpr) {
          const subjUnary = subject as UnaryExpr;
          if (subjUnary.op === UnaryOp.TYPEOF
              && subjUnary.expr instanceof IdentifierExpr
              && singleton instanceof LiteralExpr
              && (singleton as LiteralExpr).value instanceof StringLiteral) {
            const id = subjUnary.expr as IdentifierExpr;
            const literal = (singleton as LiteralExpr).value as StringLiteral;
            if (this.currentType(id.name, declaredTypeOf) instanceof TypeUnknown) {
              const text = literal.value;
              let type: DealType | null = null;
              if (text === 'undefined') {
                type = TypeUndefined.INSTANCE;
              } else if (text === 'boolean') {
                type = TypeBoolean.INSTANCE;
              } else if (text === 'number') {
                type = TypeNumber.INSTANCE;
              } else if (text === 'string') {
                type = TypeString.INSTANCE;
              }
              if (type !== null) {
                this.narrow(id.name, type);
              }
            }
            return;
          }
        }
      }
    }
  }

  narrow(name: string, type: DealType): void {
    this.narrowed.set(name, type);
    this.lost.delete(name);
  }

  private currentType(name: string, declaredTypeOf: DeclaredTypeResolver): DealType {
    const v = this.narrowed.get(name);
    return v === undefined ? declaredTypeOf(name) : v;
  }

  private static isNullish(expression: ExpressionNode): boolean {
    if (NullNarrowing.isNullLiteral(expression)) {
      return true;
    }
    return expression instanceof IdentifierExpr && (expression as IdentifierExpr).name === 'undefined';
  }

  private refineNullish(subject: ExpressionNode, singleton: ExpressionNode, matching: boolean,
                        declaredTypeOf: DeclaredTypeResolver): void {
    if (!(subject instanceof IdentifierExpr)) {
      return;
    }
    const id = subject as IdentifierExpr;
    const isUndefinedSingleton = singleton instanceof IdentifierExpr;
    const current = this.currentType(id.name, declaredTypeOf);
    if (matching) {
      this.narrow(id.name, isUndefinedSingleton ? TypeUndefined.INSTANCE : TypeNull.INSTANCE);
    } else if (current instanceof TypeNullable) {
      if (isUndefinedSingleton && current.inner instanceof TypeUndefined && current.admitsNull) {
        this.narrow(id.name, TypeNull.INSTANCE);
        return;
      }
      const nullFlag = current.admitsNull && isUndefinedSingleton;
      const undefinedFlag = current.admitsUndefined && !isUndefinedSingleton;
      this.narrow(id.name, !nullFlag && !undefinedFlag ? current.inner
        : new TypeNullable(current.inner, nullFlag, undefinedFlag));
    }
  }

  getNarrowedType(varName: string): DealType | null {
    const v = this.narrowed.get(varName);
    return v === undefined ? null : v;
  }

  onAssignment(varName: string): void {
    this.narrowed.delete(varName);
    this.lost.delete(varName);
  }

  shadowDepth(): number {
    return this.shadowFrames.length;
  }

  pushShadowFrame(): void {
    this.shadowFrames.push([]);
  }

  recordShadowed(varName: string, type: DealType | null): void {
    if (this.shadowFrames.length === 0) {
      return;
    }
    const hiddenKey = this.nextShadowKey();
    const current = this.narrowed.get(varName);
    const value = current !== undefined ? current : type;
    if (value !== null) {
      this.narrowed.set(hiddenKey, value);
    }
    this.narrowed.delete(varName);
    const lost = this.lost.get(varName);
    if (lost !== undefined) {
      this.lost.set(hiddenKey, lost);
    }
    this.lost.delete(varName);
    this.shadowFrames[this.shadowFrames.length - 1].push(
      new NarrowingEntry(varName, hiddenKey, value, lost));
  }

  private nextShadowKey(): string {
    while (true) {
      this.shadowCounter++;
      const candidate = '\u0000shadow:' + this.shadowCounter;
      if (this.narrowed.has(candidate) || this.lost.has(candidate)) {
        continue;
      }
      let used = false;
      for (let i = 0; i < this.shadowFrames.length; i++) {
        const frame = this.shadowFrames[i];
        for (let j = 0; j < frame.length; j++) {
          if (frame[j].hiddenKey === candidate) {
            used = true;
            break;
          }
        }
        if (used) {
          break;
        }
      }
      if (!used) {
        return candidate;
      }
    }
  }

  popShadowFrame(): void {
    if (this.shadowFrames.length === 0) {
      return;
    }
    const frame = this.shadowFrames.pop();
    if (frame !== undefined) {
      for (let i = 0; i < frame.length; i++) {
        const entry = frame[i];
        const hiddenValue = this.narrowed.get(entry.hiddenKey);
        this.narrowed.delete(entry.key);
        if (hiddenValue !== undefined) {
          this.narrowed.set(entry.key, hiddenValue);
        }
        const hiddenLost = this.lost.get(entry.hiddenKey);
        this.lost.delete(entry.key);
        if (hiddenLost !== undefined) {
          this.lost.set(entry.key, hiddenLost);
        }
        this.narrowed.delete(entry.hiddenKey);
        this.lost.delete(entry.hiddenKey);
      }
    }
  }

  invalidate(varName: string): void {
    this.onAssignment(varName);
  }

  invalidateAll(): void {
    this.narrowed.clear();
    this.lost.clear();
    this.invalidateProperties();
  }

  merge(other: NullNarrowing): void {
    const toRemove: string[] = [];
    this.narrowed.forEach((value, key) => {
      const otherType = other.narrowed.get(key);
      if (otherType === undefined || !Types.equals(value, otherType)) {
        toRemove.push(key);
      }
    });
    for (let i = 0; i < toRemove.length; i++) {
      this.narrowed.delete(toRemove[i]);
    }
    this.properties.forEach((fields: Map<string, DealType>, binding: Symbol) => {
      const otherFields = other.properties.get(binding);
      fields.forEach((type: DealType, field: string) => {
        const otherType = otherFields?.get(field);
        if (otherType === undefined || !Types.equals(type, otherType)) {
          fields.delete(field);
        }
      });
      if (fields.size === 0) {
        this.properties.delete(binding);
      }
    });
    this.propertyRevision = Math.max(this.propertyRevision, other.propertyRevision);
    this.lost.forEach((value: LostBindingRefinement, name: string) => {
      if (!NullNarrowing.sameLoss(value, other.lost.get(name))) {
        this.lost.delete(name);
      }
    });
    this.mergeShadowFrames(other);
  }

  private static sameLoss(left: LostBindingRefinement | undefined,
                          right: LostBindingRefinement | undefined): boolean {
    if (left === undefined || right === undefined) {
      return left === right;
    }
    return left.range === right.range && left.operation === right.operation
      && Types.equals(left.previous, right.previous);
  }

  private mergeShadowFrames(other: NullNarrowing): void {
    const mine: NarrowingEntry[][] = this.shadowFrames.slice();
    const theirs: NarrowingEntry[][] = other.shadowFrames.slice();
    const depth = mine.length < theirs.length ? mine.length : theirs.length;
    for (let i = 0; i < depth; i++) {
      const merged: NarrowingEntry[] = [];
      for (let j = 0; j < mine[i].length; j++) {
        const entry = mine[i][j];
        for (let k = 0; k < theirs[i].length; k++) {
          if (entry.key === theirs[i][k].key && entry.hiddenKey === theirs[i][k].hiddenKey
            && Types.equals(entry.value, theirs[i][k].value)
            && NullNarrowing.sameLoss(entry.lost, theirs[i][k].lost)) {
            merged.push(entry);
            break;
          }
        }
      }
      mine[i] = merged;
    }
    this.shadowFrames = [];
    for (let i = mine.length - 1; i >= 0; i--) {
      this.shadowFrames.push(mine[i]);
    }
  }

  narrowedVariableNames(): Set<string> {
    const out = new Set<string>();
    this.narrowed.forEach((value, key) => {
      out.add(key);
    });
    return out;
  }

  private static isNullLiteral(expr: ExpressionNode): boolean {
    return expr instanceof LiteralExpr && expr.value instanceof NullLiteral;
  }
}
