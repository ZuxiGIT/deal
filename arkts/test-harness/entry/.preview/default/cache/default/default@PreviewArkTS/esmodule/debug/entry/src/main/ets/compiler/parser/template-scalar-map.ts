import { ScalarSourceCursor } from "@bundle:dev.deal.harness/entry/ets/compiler/source/scalar-cursor";
import { Token } from "@bundle:dev.deal.harness/entry/ets/compiler/lexer/token";
export class TemplateScalarMap {
    private baseLine: number;
    private baseCol: number;
    private templateTokenStartScalarOffset: number;
    private expressionStartRawScalarIndex: number;
    private expressionEndRawScalarIndex: number;
    private rawLine: number[];
    private rawColumn: number[];
    constructor(raw: string, baseLine: number, baseCol: number, templateTokenStartScalarOffset: number, expressionStartRawScalarIndex: number, expressionEndRawScalarIndex: number) {
        this.baseLine = baseLine;
        this.baseCol = baseCol;
        this.templateTokenStartScalarOffset = templateTokenStartScalarOffset;
        this.expressionStartRawScalarIndex = expressionStartRawScalarIndex;
        this.expressionEndRawScalarIndex = expressionEndRawScalarIndex > expressionStartRawScalarIndex
            ? expressionEndRawScalarIndex : expressionStartRawScalarIndex;
        const content = raw === null ? '' : raw;
        const total = ScalarSourceCursor.scalarCount(content);
        this.rawLine = [];
        this.rawColumn = [];
        const cursor = new ScalarSourceCursor(content);
        for (let i: number = 0; i <= total; i++) {
            this.rawLine.push(baseLine + cursor.line() - 1);
            this.rawColumn.push(cursor.line() === 1 ? baseCol + cursor.column() : cursor.column());
            if (i < total) {
                cursor.advance();
            }
        }
    }
    sourceLine(): number {
        return this.baseLine;
    }
    hasTemplateScalarOffsets(): boolean {
        return this.templateTokenStartScalarOffset >= 0;
    }
    expressionStartRawScalarIndexValue(): number {
        return this.expressionStartRawScalarIndex;
    }
    decodedScalarCount(): number {
        return this.expressionEndRawScalarIndex - this.expressionStartRawScalarIndex;
    }
    decodedToRawStart(decodedIndex: number): number {
        const count = this.decodedScalarCount();
        let d = decodedIndex < 0 ? 0 as number : decodedIndex;
        if (d > count) {
            d = count;
        }
        return this.expressionStartRawScalarIndex + d;
    }
    decodedToRawEnd(decodedIndex: number): number {
        const maxIndex = this.decodedScalarCount() - 1 > 0 ? this.decodedScalarCount() - 1 : 0 as number;
        let d = decodedIndex < 0 ? 0 as number : decodedIndex;
        if (d > maxIndex) {
            d = maxIndex;
        }
        return this.expressionStartRawScalarIndex + d + 1;
    }
    sourceOffsetAtRawScalar(rawScalarIndex: number): number {
        if (!this.hasTemplateScalarOffsets()) {
            return Token.UNKNOWN_OFFSET;
        }
        return this.templateTokenStartScalarOffset + 1 + this.clampRaw(rawScalarIndex);
    }
    sourceLineAtRawScalar(rawScalarIndex: number): number {
        return this.rawLine[this.clampRaw(rawScalarIndex)];
    }
    sourceColumnAtRawScalar(rawScalarIndex: number): number {
        return this.rawColumn[this.clampRaw(rawScalarIndex)];
    }
    private clampRaw(rawScalarIndex: number): number {
        const maxIndex = this.rawLine.length - 1;
        let index = rawScalarIndex < 0 ? 0 as number : rawScalarIndex;
        if (index > maxIndex) {
            index = maxIndex as number;
        }
        return index;
    }
    static positionAt(raw: string, baseLine: number, baseCol: number, rawScalarIndex: number): number[] {
        const content = raw === null ? '' : raw;
        const total = ScalarSourceCursor.scalarCount(content);
        let index = rawScalarIndex < 0 ? 0 as number : rawScalarIndex;
        if (index > total) {
            index = total;
        }
        const cursor = new ScalarSourceCursor(content);
        for (let i: number = 0; i < index; i++) {
            cursor.advance();
        }
        const line = baseLine + cursor.line() - 1;
        const column = cursor.line() === 1 ? baseCol + cursor.column() : cursor.column();
        return [line, column];
    }
}
