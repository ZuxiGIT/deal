// Diagnostic range carriers — port of deal.diagnostics.DiagnosticRange,
// RangeOrigin and DiagnosticNote.
export class RangeOrigin {
    readonly name: string;
    private constructor(name: string) {
        this.name = name;
    }
    static readonly SOURCE: RangeOrigin = new RangeOrigin('SOURCE');
    static readonly SYNTHETIC: RangeOrigin = new RangeOrigin('SYNTHETIC');
}
export class DiagnosticRange {
    readonly file: string;
    readonly startLine: number;
    readonly startColumn: number;
    readonly endLine: number;
    readonly endColumn: number;
    readonly startScalarOffset: number;
    readonly endScalarOffset: number;
    readonly scalarLength: number;
    readonly origin: RangeOrigin;
    constructor(file: string, startLine: number, startColumn: number, endLine: number, endColumn: number, startScalarOffset: number, endScalarOffset: number, scalarLength: number, origin: RangeOrigin) {
        this.file = file;
        this.startLine = startLine;
        this.startColumn = startColumn;
        this.endLine = endLine;
        this.endColumn = endColumn;
        this.startScalarOffset = startScalarOffset;
        this.endScalarOffset = endScalarOffset;
        this.scalarLength = scalarLength;
        this.origin = origin;
    }
    static synthetic(file: string): DiagnosticRange {
        return new DiagnosticRange(file === null ? '' : file, 1 as number, 1 as number, 1 as number, 1 as number, 0 as number, 0 as number, 0 as number, RangeOrigin.SYNTHETIC);
    }
    hasScalarOffsets(): boolean {
        return this.startScalarOffset >= 0 && this.endScalarOffset >= 0;
    }
    isCanonicalSynthetic(): boolean {
        return this.origin === RangeOrigin.SYNTHETIC
            && this.startLine === 1 && this.startColumn === 1
            && this.endLine === 1 && this.endColumn === 1
            && this.startScalarOffset === 0 && this.endScalarOffset === 0
            && this.scalarLength === 0;
    }
}
export class DiagnosticNote {
    readonly message: string;
    readonly range: DiagnosticRange | null;
    constructor(message: string, range: DiagnosticRange | null) {
        if (message === null) {
            throw new Error('message must not be null');
        }
        this.message = message;
        this.range = range;
    }
}
