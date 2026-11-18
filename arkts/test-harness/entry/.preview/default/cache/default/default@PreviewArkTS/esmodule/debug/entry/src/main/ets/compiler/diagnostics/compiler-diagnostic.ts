import type { DiagnosticCode } from './diagnostic-code';
import { DiagnosticNote, DiagnosticRange, RangeOrigin } from "@bundle:dev.deal.harness/entry/ets/compiler/diagnostics/range";
export class CompilerDiagnostic {
    readonly code: string;
    readonly severity: string;
    readonly message: string;
    readonly range: DiagnosticRange;
    readonly notes: DiagnosticNote[];
    constructor(code: string, severity: string, message: string, range: DiagnosticRange | null, notes: DiagnosticNote[] | null) {
        if (code === null || code.length === 0) {
            throw new Error('code must not be null or empty');
        }
        if (severity === null || severity.length === 0) {
            throw new Error('severity must not be null or empty');
        }
        if (message === null || message.length === 0) {
            throw new Error('message must not be null or empty');
        }
        let normalizedNotes: DiagnosticNote[] = notes === null ? [] : notes.slice();
        let r: DiagnosticRange = range === null ? DiagnosticRange.synthetic('') : range;
        if (range === null) {
            r = DiagnosticRange.synthetic('');
            normalizedNotes.push(new DiagnosticNote('internal range defect: null range', null));
        }
        else if (r.file === null) {
            r = DiagnosticRange.synthetic('');
            normalizedNotes.push(new DiagnosticNote('internal range defect: null range file', null));
        }
        else if (r.origin === null) {
            r = DiagnosticRange.synthetic(r.file);
            normalizedNotes.push(new DiagnosticNote('internal range defect: null origin', null));
        }
        else if (r.origin === RangeOrigin.SYNTHETIC && !r.isCanonicalSynthetic()) {
            r = DiagnosticRange.synthetic(r.file);
            normalizedNotes.push(new DiagnosticNote('internal range defect: non-canonical synthetic range', null));
        }
        else if (r.startScalarOffset < 0 || r.endScalarOffset < 0) {
            r = DiagnosticRange.synthetic(r.file);
            normalizedNotes.push(new DiagnosticNote('internal range defect: unknown or negative scalar offsets', null));
        }
        else if (r.endScalarOffset < r.startScalarOffset) {
            r = DiagnosticRange.synthetic(r.file);
            normalizedNotes.push(new DiagnosticNote('internal range defect: inverted scalar offsets', null));
        }
        else {
            const invalidPositions = r.startLine < 1 || r.startColumn < 1
                || r.endLine < 1 || r.endColumn < 1
                || r.endLine < r.startLine
                || (r.endLine === r.startLine && r.endColumn < r.startColumn);
            if (invalidPositions) {
                const sLine: number = r.startLine < 1 ? 1 as number : r.startLine;
                const sCol: number = r.startColumn < 1 ? 1 as number : r.startColumn;
                r = new DiagnosticRange(r.file, sLine, sCol, sLine, sCol, r.startScalarOffset, r.startScalarOffset, 0, r.origin);
                normalizedNotes.push(new DiagnosticNote('internal range defect: invalid line or column positions', null));
            }
            const computedLength = r.endScalarOffset - r.startScalarOffset;
            if (r.scalarLength !== computedLength) {
                r = new DiagnosticRange(r.file, r.startLine, r.startColumn, r.endLine, r.endColumn, r.startScalarOffset, r.endScalarOffset, computedLength, r.origin);
                normalizedNotes.push(new DiagnosticNote('internal range defect: scalar length mismatch', null));
            }
        }
        let normalizedSeverity = severity;
        if (normalizedSeverity !== 'error' && normalizedSeverity !== 'warning') {
            normalizedSeverity = 'error';
            normalizedNotes.push(new DiagnosticNote('internal range defect: unknown severity', null));
        }
        this.code = code;
        this.severity = normalizedSeverity;
        this.message = message;
        this.range = r;
        this.notes = normalizedNotes;
    }
    static error(dCode: DiagnosticCode, message: string, range: DiagnosticRange): CompilerDiagnostic {
        return new CompilerDiagnostic(dCode.code, 'error', message, range, null);
    }
    static warning(dCode: DiagnosticCode, message: string, range: DiagnosticRange): CompilerDiagnostic {
        return new CompilerDiagnostic(dCode.code, 'warning', message, range, null);
    }
}
