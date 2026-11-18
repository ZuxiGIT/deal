import type { TokenType } from '../ast/token-type';
import { DiagnosticRange, RangeOrigin } from "@bundle:dev.deal.harness/entry/ets/compiler/diagnostics/range";
export class Token {
    static readonly UNKNOWN_OFFSET: number = -1 as number;
    readonly type: TokenType;
    readonly lexeme: string;
    readonly line: number;
    readonly column: number;
    readonly length: number;
    readonly startScalarOffset: number;
    readonly scalarLength: number;
    constructor(type: TokenType, lexeme: string, line: number, column: number, length: number, startScalarOffset: number, scalarLength: number) {
        if (type === null) {
            throw new Error('type must not be null');
        }
        if (lexeme === null) {
            throw new Error('lexeme must not be null');
        }
        if (line < 1) {
            throw new Error('line must be >= 1, got ' + line);
        }
        if (column < 1) {
            throw new Error('column must be >= 1, got ' + column);
        }
        if (length < 0) {
            throw new Error('length must be >= 0, got ' + length);
        }
        this.type = type;
        this.lexeme = lexeme;
        this.line = line;
        this.column = column;
        this.length = length;
        this.startScalarOffset = startScalarOffset;
        this.scalarLength = scalarLength;
    }
    hasScalarOffsets(): boolean {
        return this.startScalarOffset >= 0 && this.scalarLength >= 0;
    }
    endScalarOffset(): number {
        return this.hasScalarOffsets() ? this.startScalarOffset + this.scalarLength : Token.UNKNOWN_OFFSET;
    }
    range(file: string): DiagnosticRange {
        const f = file === null ? '' : file;
        if (!this.hasScalarOffsets()) {
            return DiagnosticRange.synthetic(f);
        }
        return new DiagnosticRange(f, this.line, this.column, this.line, this.column + this.scalarLength, this.startScalarOffset, this.startScalarOffset + this.scalarLength, this.scalarLength, RangeOrigin.SOURCE);
    }
    toString(): string {
        return this.type.name + "('" + this.lexeme + "')@" + this.line + ':' + this.column;
    }
}
