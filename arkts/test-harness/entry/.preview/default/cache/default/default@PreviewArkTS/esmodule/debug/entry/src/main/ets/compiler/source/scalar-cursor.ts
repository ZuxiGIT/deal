// ScalarSourceCursor — port of deal.source.ScalarSourceCursor.
//
// The single owner of decoded-Unicode-scalar position arithmetic: one code
// point is one scalar (a surrogate pair is one advance/column/offset, an
// unpaired surrogate is one recovery unit); LF/CRLF/CR line handling with the
// CRLF-two-scalars-one-line-break rule; lines/columns 1-based, scalar offsets
// 0-based. Never throws: advance at end returns -1, peek at end returns -1,
// reset with a null mark is a no-op.
export class ScalarPosition {
    readonly line: number;
    readonly column: number;
    readonly scalarOffset: number;
    constructor(line: number, column: number, scalarOffset: number) {
        if (line < 1) {
            throw new Error('line must be >= 1, got ' + line);
        }
        if (column < 1) {
            throw new Error('column must be >= 1, got ' + column);
        }
        if (scalarOffset < 0) {
            throw new Error('scalarOffset must be >= 0, got ' + scalarOffset);
        }
        this.line = line;
        this.column = column;
        this.scalarOffset = scalarOffset;
    }
}
export class SourceScalarRange {
    readonly startLine: number;
    readonly startColumn: number;
    readonly endLine: number;
    readonly endColumn: number;
    readonly startScalarOffset: number;
    readonly endScalarOffset: number;
    constructor(startLine: number, startColumn: number, endLine: number, endColumn: number, startScalarOffset: number, endScalarOffset: number) {
        this.startLine = startLine;
        this.startColumn = startColumn;
        this.endLine = endLine;
        this.endColumn = endColumn;
        this.startScalarOffset = startScalarOffset;
        this.endScalarOffset = endScalarOffset;
    }
    scalarLength(): number {
        return this.endScalarOffset - this.startScalarOffset;
    }
}
export class ScalarCursorMark {
    readonly line: number;
    readonly column: number;
    readonly scalarOffset: number;
    readonly index: number;
    constructor(line: number, column: number, scalarOffset: number, index: number) {
        this.line = line;
        this.column = column;
        this.scalarOffset = scalarOffset;
        this.index = index;
    }
}
export class ScalarSourceCursor {
    private source: string;
    private srcIndex: number = 0;
    private srcLine: number = 1;
    private srcColumn: number = 1;
    private srcScalarOffset: number = 0;
    constructor(source: string) {
        this.source = source === null ? '' : source;
    }
    position(): ScalarPosition {
        return new ScalarPosition(this.srcLine, this.srcColumn, this.srcScalarOffset);
    }
    line(): number {
        return this.srcLine;
    }
    column(): number {
        return this.srcColumn;
    }
    scalarOffset(): number {
        return this.srcScalarOffset;
    }
    index(): number {
        return this.srcIndex;
    }
    atEnd(): boolean {
        return this.srcIndex >= this.source.length;
    }
    peekScalar(): number {
        if (this.atEnd()) {
            return -1;
        }
        const c = this.source.charCodeAt(this.srcIndex);
        if (c >= 0xD800 && c <= 0xDBFF && this.srcIndex + 1 < this.source.length) {
            const lo = this.source.charCodeAt(this.srcIndex + 1);
            if (lo >= 0xDC00 && lo <= 0xDFFF) {
                return ((c - 0xD800) << 10) + (lo - 0xDC00) + 0x10000;
            }
        }
        return c;
    }
    advance(): number {
        if (this.atEnd()) {
            return -1 as number;
        }
        const scalar = this.peekScalar();
        if (scalar === 0x0A) {
            if (this.srcIndex > 0 && this.source.charCodeAt(this.srcIndex - 1) === 0x0D) {
                // CRLF continuation: the line break was counted at the '\r'.
            }
            else {
                this.srcLine++;
                this.srcColumn = 1;
            }
        }
        else if (scalar === 0x0D) {
            this.srcLine++;
            this.srcColumn = 1;
        }
        else {
            this.srcColumn++;
        }
        this.srcIndex = this.srcIndex + (scalar > 0xFFFF ? 2 as number : 1 as number);
        this.srcScalarOffset++;
        return scalar;
    }
    mark(): ScalarCursorMark {
        return new ScalarCursorMark(this.srcLine, this.srcColumn, this.srcScalarOffset, this.srcIndex);
    }
    reset(mark: ScalarCursorMark | null): void {
        if (mark === null) {
            return;
        }
        this.srcLine = mark.line;
        this.srcColumn = mark.column;
        this.srcScalarOffset = mark.scalarOffset;
        this.srcIndex = mark.index;
    }
    static scalarCount(s: string): number {
        if (s === null) {
            return 0;
        }
        return ScalarSourceCursor.scalarCountRange(s, 0 as number, s.length);
    }
    static scalarCountRange(s: string, from: number, to: number): number {
        if (s === null) {
            return 0;
        }
        const len = s.length;
        let f = from < 0 ? 0 as number : from;
        if (f > len) {
            f = len;
        }
        let t = to < 0 ? 0 as number : to;
        if (t > len) {
            t = len;
        }
        let count: number = 0;
        let i = f;
        while (i < t) {
            const c = s.charCodeAt(i);
            if (c >= 0xD800 && c <= 0xDBFF && i + 1 < t) {
                const next = s.charCodeAt(i + 1);
                if (next >= 0xDC00 && next <= 0xDFFF) {
                    i += 2;
                }
                else {
                    i += 1;
                }
            }
            else {
                i += 1;
            }
            count++;
        }
        return count;
    }
}
