import { IdentifierExpr, UnaryExpr, BinaryExpr, LiteralExpr, NullLiteral, StringLiteral } from "@bundle:dev.deal.harness/entry/ets/compiler/ast/nodes";
import type { ExpressionNode } from "@bundle:dev.deal.harness/entry/ets/compiler/ast/nodes";
import { TypeNull, TypeUndefined, TypeUnknown, TypeBoolean, TypeNumber, TypeString, TypeNullable } from "@bundle:dev.deal.harness/entry/ets/compiler/types/types";
import type { DealType } from "@bundle:dev.deal.harness/entry/ets/compiler/types/types";
import { BinaryOp } from "@bundle:dev.deal.harness/entry/ets/compiler/ast/nodes";
import { UnaryOp } from "@bundle:dev.deal.harness/entry/ets/compiler/ast/nodes";
import { Types } from "@bundle:dev.deal.harness/entry/ets/compiler/types/types";
type DeclaredTypeResolver = (name: string) => DealType;
class NarrowingEntry {
    readonly key: string;
    readonly value: DealType;
    constructor(key: string, value: DealType) {
        this.key = key;
        this.value = value;
    }
}
export class NullNarrowing {
    private narrowed: Map<string, DealType> = new Map<string, DealType>();
    private shadowFrames: NarrowingEntry[][] = [];
    branch(): NullNarrowing {
        const copy = new NullNarrowing();
        this.narrowed.forEach((value, key) => {
            copy.narrowed.set(key, value);
        });
        for (let i = 0; i < this.shadowFrames.length; i++) {
            copy.shadowFrames.push(this.shadowFrames[i].slice());
        }
        return copy;
    }
    onIfCondition(cond: ExpressionNode, enterTrueBranch: boolean, declaredTypeOf: DeclaredTypeResolver): void {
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
                            }
                            else if (text === 'boolean') {
                                type = TypeBoolean.INSTANCE;
                            }
                            else if (text === 'number') {
                                type = TypeNumber.INSTANCE;
                            }
                            else if (text === 'string') {
                                type = TypeString.INSTANCE;
                            }
                            if (type !== null) {
                                this.narrowed.set(id.name, type);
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
    private refineNullish(subject: ExpressionNode, singleton: ExpressionNode, matching: boolean, declaredTypeOf: DeclaredTypeResolver): void {
        if (!(subject instanceof IdentifierExpr)) {
            return;
        }
        const id = subject as IdentifierExpr;
        const isUndefinedSingleton = singleton instanceof IdentifierExpr;
        const current = this.currentType(id.name, declaredTypeOf);
        if (matching) {
            this.narrowed.set(id.name, isUndefinedSingleton ? TypeUndefined.INSTANCE : TypeNull.INSTANCE);
        }
        else if (current instanceof TypeNullable) {
            if (isUndefinedSingleton && current.inner instanceof TypeUndefined && current.admitsNull) {
                this.narrowed.set(id.name, TypeNull.INSTANCE);
                return;
            }
            const nullFlag = current.admitsNull && isUndefinedSingleton;
            const undefinedFlag = current.admitsUndefined && !isUndefinedSingleton;
            this.narrowed.set(id.name, !nullFlag && !undefinedFlag ? current.inner
                : new TypeNullable(current.inner, nullFlag, undefinedFlag));
        }
    }
    getNarrowedType(varName: string): DealType | null {
        const v = this.narrowed.get(varName);
        return v === undefined ? null : v;
    }
    onAssignment(varName: string): void {
        this.narrowed.delete(varName);
    }
    pushShadowFrame(): void {
        this.shadowFrames.push([]);
    }
    recordShadowed(varName: string, type: DealType): void {
        if (this.shadowFrames.length > 0) {
            this.shadowFrames[this.shadowFrames.length - 1].push(new NarrowingEntry(varName, type));
        }
    }
    popShadowFrame(): void {
        if (this.shadowFrames.length === 0) {
            return;
        }
        const frame = this.shadowFrames.pop();
        if (frame !== undefined) {
            for (let i = 0; i < frame.length; i++) {
                this.narrowed.set(frame[i].key, frame[i].value);
            }
        }
    }
    invalidate(varName: string): void {
        this.narrowed.delete(varName);
    }
    invalidateAll(): void {
        this.narrowed.clear();
        for (let i = 0; i < this.shadowFrames.length; i++) {
            this.shadowFrames[i] = [];
        }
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
        this.mergeShadowFrames(other);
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
                    if (entry.key === theirs[i][k].key && Types.equals(entry.value, theirs[i][k].value)) {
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
