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

  constructor(status: ScanStatus, endIndex: number, segments: TemplateSegment[],
              violations: TemplateViolation[]) {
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
  static scan(source: string, start: number, v16Syntax: boolean = false): TemplateScan {
    return TemplateScanner.scanContent(source, start, v16Syntax);
  }

  static validStringEscape(source: string, pos: number): boolean {
    const next = source.charCodeAt(pos);
    if (next === 0x6E || next === 0x72 || next === 0x74 || next === 0x62
        || next === 0x66 || next === 0x76 || next === 0x5C || next === 0x22
        || next === 0x27 || next === 0x0A || next === 0x0D) {
      return true;
    }
    if (next === 0x30 || next === 0x78 || next === 0x75) {
      return !TemplateScanner.invalidEscape(source, pos, next);
    }
    return false;
  }

  static decodeText(raw: string): string {
    let out = '';
    for (let i: number = 0; i < raw.length; i++) {
      let c = raw.charCodeAt(i);
      if (c === 0x0D) {
        out += '\n';
        if (i + 1 < raw.length && raw.charCodeAt(i + 1) === 0x0A) {
          i++;
        }
        continue;
      }
      if (c !== 0x5C || i + 1 === raw.length) {
        out += String.fromCharCode(c);
        continue;
      }
      i++;
      c = raw.charCodeAt(i);
      if (c === 0x6E) {
        out += '\n';
      } else if (c === 0x72) {
        out += '\r';
      } else if (c === 0x74) {
        out += '\t';
      } else if (c === 0x62) {
        out += '\b';
      } else if (c === 0x66) {
        out += '\f';
      } else if (c === 0x76) {
        out += '\u000b';
      } else if (c === 0x30) {
        out += '\u0000';
      } else if (c === 0x0A || c === 0x2028 || c === 0x2029) {
        // A line continuation contributes no character.
      } else if (c === 0x0D) {
        if (i + 1 < raw.length && raw.charCodeAt(i + 1) === 0x0A) {
          i++;
        }
      } else if (c === 0x78 || c === 0x75) {
        const braces = c === 0x75 && i + 1 < raw.length && raw.charCodeAt(i + 1) === 0x7B;
        const start = i + (braces ? 2 : 1);
        const end = braces ? raw.indexOf('}', start) : start + (c === 0x78 ? 2 : 4);
        if (end < start || end > raw.length) {
          out += String.fromCharCode(c);
          break;
        }
        try {
          let point: number = 0;
          for (let digit: number = start; digit < end; digit++) {
            const value = TemplateScanner.hex(raw.charCodeAt(digit));
            if (value < 0 || point > 0x10ffff / 16) {
              throw new Error('invalid escape');
            }
            point = point * 16 + value;
          }
          out += String.fromCodePoint(point);
          i = braces ? end : end - 1;
        } catch (error) {
          out += String.fromCharCode(c);
        }
      } else {
        out += String.fromCharCode(c);
      }
    }
    return out;
  }

  private static scanContent(source: string, start: number, v16Syntax: boolean): TemplateScan {
    const segments: TemplateSegment[] = [];
    const violations: TemplateViolation[] = [];
    let pos: number = start < 0 ? 0 as number : start;
    let textStart = pos;

    while (pos < source.length) {
      const c = source.charCodeAt(pos);

      if (!v16Syntax && (c === 0x0A || c === 0x0D)) {
        TemplateScanner.addText(segments, textStart, pos);
        return new TemplateScan(ScanStatus.TEXT_LINE_TERMINATOR, pos, segments.slice(), violations.slice());
      }
      if (c === 0x60) {
        TemplateScanner.addText(segments, textStart, pos);
        if (!v16Syntax) {
          TemplateScanner.recordTrailingBackslashes(source, textStart, pos, pos + 1,
            TemplateDelimiter.CLOSING_BACKTICK, violations);
        }
        return new TemplateScan(ScanStatus.TERMINATED, pos + 1, segments.slice(), violations.slice());
      }
      if (c === 0x24 && pos + 1 < source.length && source.charCodeAt(pos + 1) === 0x7B) {
        TemplateScanner.addText(segments, textStart, pos);
        if (!v16Syntax) {
          TemplateScanner.recordTrailingBackslashes(source, textStart, pos, pos + 2,
            TemplateDelimiter.INTERPOLATION_OPENER, violations);
        }
        const opener = pos;
        const exprStart = pos + 2;
        const interp = TemplateScanner.scanInterpolation(source, exprStart, v16Syntax);
        if (interp.terminated) {
          segments.push(new TemplateSegment(opener, interp.index, true, false));
          pos = interp.index + 1;
          textStart = pos;
          continue;
        }
        segments.push(new TemplateSegment(opener, interp.index, true, true));
        if (interp.outerTerminator >= 0) {
          return new TemplateScan(ScanStatus.TERMINATED, interp.outerTerminator + 1,
            segments.slice(), violations.slice());
        }
        return new TemplateScan(interp.status as ScanStatus, interp.index,
          segments.slice(), violations.slice());
      }

      if (c === 0x5C) {
        if (v16Syntax) {
          const next = pos + 1;
          if (next < source.length
              && TemplateScanner.invalidEscape(source, next, source.charCodeAt(next))) {
            violations.push(new TemplateViolation(pos, next + 1, TemplateDelimiter.ESCAPE_PREFIX));
          }
          if (next < source.length && source.charCodeAt(next) === 0x0D
              && next + 1 < source.length && source.charCodeAt(next + 1) === 0x0A) {
            pos = next + 2;
          } else {
            pos = Math.min(next + 1, source.length);
          }
          continue;
        }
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

  private static recordTrailingBackslashes(source: string, textStart: number, delimiterStart: number,
                                           delimiterEnd: number, delimiter: TemplateDelimiter,
                                           violations: TemplateViolation[]): void {
    let runStart = delimiterStart;
    while (runStart > textStart && source.charCodeAt(runStart - 1) === 0x5C) {
      runStart--;
    }
    if (((delimiterStart - runStart) & 1) === 1) {
      violations.push(new TemplateViolation(runStart, delimiterEnd, delimiter));
    }
  }

  private static scanInterpolation(source: string, start: number, v16Syntax: boolean): InterpolationScan {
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
        const nested = TemplateScanner.scanContent(source, pos + 1, v16Syntax);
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
