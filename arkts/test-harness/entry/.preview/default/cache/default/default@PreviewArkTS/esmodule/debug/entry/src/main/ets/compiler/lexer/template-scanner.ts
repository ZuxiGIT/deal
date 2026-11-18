// TemplateScanner — port of deal.lexer.TemplateScanner (v1.5 template-literal
// structure scanner). Pure structural walk: segments + trailing-backslash
// violations; never produces diagnostics, events or tokens.
export class ScanStatus {
    readonly name: string;
    private constructor(name: string) {
        this.name = name;
    }
    static readonly TERMINATED: ScanStatus = new ScanStatus('TERMINATED');
    static readonly TEXT_LINE_TERMINATOR: ScanStatus = new ScanStatus('TEXT_LINE_TERMINATOR');
    static readonly EOF: ScanStatus = new ScanStatus('EOF');
    static readonly UNTERMINATED_INTERPOLATION: ScanStatus = new ScanStatus('UNTERMINATED_INTERPOLATION');
}
export class TemplateDelimiter {
    readonly name: string;
    private constructor(name: string) {
        this.name = name;
    }
    static readonly CLOSING_BACKTICK: TemplateDelimiter = new TemplateDelimiter('CLOSING_BACKTICK');
    static readonly INTERPOLATION_OPENER: TemplateDelimiter = new TemplateDelimiter('INTERPOLATION_OPENER');
    static readonly ESCAPE_PREFIX: TemplateDelimiter = new TemplateDelimiter('ESCAPE_PREFIX');
}
export class TemplateSegment {
    readonly start: number;
    readonly end: number;
    readonly interpolation: boolean;
    readonly unterminated: boolean;
    constructor(start: number, end: number, interpolation: boolean, unterminated: boolean) {
        this.start = start;
        this.end = end;
        this.interpolation = interpolation;
        this.unterminated = unterminated;
    }
}
export class TemplateViolation {
    readonly start: number;
    readonly end: number;
    readonly delimiter: TemplateDelimiter;
    constructor(start: number, end: number, delimiter: TemplateDelimiter) {
        this.start = start;
        this.end = end;
        this.delimiter = delimiter;
    }
}
export class TemplateScan {
    readonly status: ScanStatus;
    readonly endIndex: number;
    readonly segments: TemplateSegment[];
    readonly violations: TemplateViolation[];
    constructor(status: ScanStatus, endIndex: number, segments: TemplateSegment[], violations: TemplateViolation[]) {
        this.status = status;
        this.endIndex = endIndex;
        this.segments = segments;
        this.violations = violations;
    }
}
class InterpolationScan {
    readonly terminated: boolean;
    readonly status: ScanStatus | null;
    readonly index: number;
    readonly outerTerminator: number;
    constructor(terminated: boolean, status: ScanStatus | null, index: number, outerTerminator: number) {
        this.terminated = terminated;
        this.status = status;
        this.index = index;
        this.outerTerminator = outerTerminator;
    }
}
export class TemplateScanner {
    static scan(source: string, start: number): TemplateScan {
        return TemplateScanner.scanContent(source, start);
    }
    private static scanContent(source: string, start: number): TemplateScan {
        const segments: TemplateSegment[] = [];
        const violations: TemplateViolation[] = [];
        let pos: number = start < 0 ? 0 as number : start;
        let textStart = pos;
        while (pos < source.length) {
            const c = source.charCodeAt(pos);
            if (c === 0x0A || c === 0x0D) {
                TemplateScanner.addText(segments, textStart, pos);
                return new TemplateScan(ScanStatus.TEXT_LINE_TERMINATOR, pos, segments.slice(), violations.slice());
            }
            if (c === 0x60) {
                TemplateScanner.addText(segments, textStart, pos);
                TemplateScanner.recordTrailingBackslashes(source, textStart, pos, pos + 1, TemplateDelimiter.CLOSING_BACKTICK, violations);
                return new TemplateScan(ScanStatus.TERMINATED, pos + 1, segments.slice(), violations.slice());
            }
            if (c === 0x24 && pos + 1 < source.length && source.charCodeAt(pos + 1) === 0x7B) {
                TemplateScanner.addText(segments, textStart, pos);
                TemplateScanner.recordTrailingBackslashes(source, textStart, pos, pos + 2, TemplateDelimiter.INTERPOLATION_OPENER, violations);
                const opener = pos;
                const exprStart = pos + 2;
                const interp = TemplateScanner.scanInterpolation(source, exprStart);
                if (interp.terminated) {
                    segments.push(new TemplateSegment(opener, interp.index, true, false));
                    pos = interp.index + 1;
                    textStart = pos;
                    continue;
                }
                segments.push(new TemplateSegment(opener, interp.index, true, true));
                if (interp.outerTerminator >= 0) {
                    return new TemplateScan(ScanStatus.TERMINATED, interp.outerTerminator + 1, segments.slice(), violations.slice());
                }
                return new TemplateScan(interp.status as ScanStatus, interp.index, segments.slice(), violations.slice());
            }
            if (c === 0x5C) {
                let end = pos + 1;
                while (end < source.length && source.charCodeAt(end) === 0x5C) {
                    end++;
                }
                if (((end - pos) & 1) !== 0 && end < source.length) {
                    const next = source.charCodeAt(end);
                    if (TemplateScanner.invalidEscape(source, end, next)) {
                        violations.push(new TemplateViolation(end - 1, end + 1, TemplateDelimiter.ESCAPE_PREFIX));
                    }
                }
                pos = end;
                continue;
            }
            pos++;
        }
        TemplateScanner.addText(segments, textStart, pos);
        return new TemplateScan(ScanStatus.EOF, pos, segments.slice(), violations.slice());
    }
    private static invalidEscape(source: string, pos: number, next: number): boolean {
        if (next >= 0x31 && next <= 0x39) {
            return true;
        }
        if (next === 0x30) {
            return pos + 1 < source.length
                && source.charCodeAt(pos + 1) >= 0x30 && source.charCodeAt(pos + 1) <= 0x39;
        }
        if (next === 0x78) {
            return !TemplateScanner.hexDigits(source, pos + 1, 2 as number);
        }
        if (next !== 0x75) {
            return false;
        }
        if (pos + 1 >= source.length || source.charCodeAt(pos + 1) !== 0x7B) {
            return !TemplateScanner.hexDigits(source, pos + 1, 4 as number);
        }
        let i: number = pos + 2;
        let value: number = 0;
        let digits: number = 0;
        while (i < source.length && TemplateScanner.hex(source.charCodeAt(i)) >= 0) {
            value = Math.min(0x110000, value * 16 + TemplateScanner.hex(source.charCodeAt(i)));
            i++;
            digits++;
        }
        return digits === 0 || value > 0x10ffff || i >= source.length || source.charCodeAt(i) !== 0x7D;
    }
    private static hexDigits(source: string, start: number, count: number): boolean {
        if (start + count > source.length) {
            return false;
        }
        for (let i: number = start; i < start + count; i++) {
            if (TemplateScanner.hex(source.charCodeAt(i)) < 0) {
                return false;
            }
        }
        return true;
    }
    private static hex(c: number): number {
        if (c >= 0x30 && c <= 0x39) {
            return c - 0x30;
        }
        if (c >= 0x61 && c <= 0x66) {
            return c - 0x61 + 10;
        }
        if (c >= 0x41 && c <= 0x46) {
            return c - 0x41 + 10;
        }
        return -1 as number;
    }
    private static recordTrailingBackslashes(source: string, textStart: number, delimiterStart: number, delimiterEnd: number, delimiter: TemplateDelimiter, violations: TemplateViolation[]): void {
        let runStart = delimiterStart;
        while (runStart > textStart && source.charCodeAt(runStart - 1) === 0x5C) {
            runStart--;
        }
        if (((delimiterStart - runStart) & 1) === 1) {
            violations.push(new TemplateViolation(runStart, delimiterEnd, delimiter));
        }
    }
    private static scanInterpolation(source: string, start: number): InterpolationScan {
        let pos = start;
        let depth = 0;
        while (pos < source.length) {
            const c = source.charCodeAt(pos);
            if (c === 0x7D) {
                if (depth === 0) {
                    return new InterpolationScan(true, null, pos, -1);
                }
                depth--;
                pos++;
                continue;
            }
            if (c === 0x7B) {
                depth++;
                pos++;
                continue;
            }
            if (c === 0x60) {
                const nestedBacktick = pos;
                const nested = TemplateScanner.scanContent(source, pos + 1);
                if (nested.status === ScanStatus.TERMINATED) {
                    pos = nested.endIndex;
                    continue;
                }
                return new InterpolationScan(false, nested.status, nestedBacktick, nestedBacktick);
            }
            if (c === 0x22 || c === 0x27) {
                pos = TemplateScanner.skipQuoted(source, pos);
                continue;
            }
            if (c === 0x2F && pos + 1 < source.length) {
                const next = source.charCodeAt(pos + 1);
                if (next === 0x2F) {
                    pos = TemplateScanner.skipLineComment(source, pos);
                    continue;
                }
                if (next === 0x2A) {
                    pos = TemplateScanner.skipBlockComment(source, pos);
                    continue;
                }
            }
            pos++;
        }
        return new InterpolationScan(false, ScanStatus.UNTERMINATED_INTERPOLATION, pos, -1);
    }
    private static addText(segments: TemplateSegment[], start: number, end: number): void {
        if (end > start) {
            segments.push(new TemplateSegment(start, end, false, false));
        }
    }
    private static skipQuoted(source: string, start: number): number {
        const quote = source.charCodeAt(start);
        let pos = start + 1;
        while (pos < source.length) {
            const c = source.charCodeAt(pos);
            if (c === 0x5C && pos + 1 < source.length) {
                pos += 2;
                continue;
            }
            if (c === quote) {
                return pos + 1;
            }
            pos++;
        }
        return pos;
    }
    private static skipLineComment(source: string, start: number): number {
        let pos = start + 2;
        while (pos < source.length) {
            const c = source.charCodeAt(pos);
            if (c === 0x0A || c === 0x0D) {
                return pos;
            }
            pos++;
        }
        return pos;
    }
    private static skipBlockComment(source: string, start: number): number {
        let pos = start + 2;
        while (pos + 1 < source.length) {
            if (source.charCodeAt(pos) === 0x2A && source.charCodeAt(pos + 1) === 0x2F) {
                return pos + 2;
            }
            pos++;
        }
        return source.length;
    }
}
