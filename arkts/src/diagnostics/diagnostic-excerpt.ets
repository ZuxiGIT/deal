import { DiagnosticRange, RangeOrigin } from './range';

export class DiagnosticExcerpt {
  static readonly MAX_UNITS: number = 240;
  readonly text: string;
  readonly startScalarOffset: number;
  readonly endScalarOffset: number;
  readonly sourceLength: number;
  readonly omittedBefore: number;
  readonly omittedAfter: number;
  readonly primaryTruncated: boolean;

  constructor(text: string, startScalarOffset: number, endScalarOffset: number,
              sourceLength: number, omittedBefore: number, omittedAfter: number,
              primaryTruncated: boolean) {
    if (text === null) {
      throw new Error('text');
    }
    if (startScalarOffset < 0 || endScalarOffset < startScalarOffset
        || endScalarOffset > sourceLength
        || text.length !== endScalarOffset - startScalarOffset
        || text.length > DiagnosticExcerpt.MAX_UNITS
        || omittedBefore !== startScalarOffset
        || omittedAfter !== sourceLength - endScalarOffset) {
      throw new Error('Invalid source excerpt geometry');
    }
    this.text = text;
    this.startScalarOffset = startScalarOffset;
    this.endScalarOffset = endScalarOffset;
    this.sourceLength = sourceLength;
    this.omittedBefore = omittedBefore;
    this.omittedAfter = omittedAfter;
    this.primaryTruncated = primaryTruncated;
  }

  static fromSource(file: string, source: string, range: DiagnosticRange | null): DiagnosticExcerpt | null {
    if (file === null) {
      throw new Error('file');
    }
    if (source === null) {
      throw new Error('source');
    }
    if (range === null || range.origin !== RangeOrigin.SOURCE || file !== range.file
        || range.startScalarOffset < 0 || range.endScalarOffset < range.startScalarOffset
        || range.endScalarOffset > source.length) {
      return null;
    }
    let start: number = range.startScalarOffset - 80;
    if (start < 0) {
      start = 0;
    }
    if (DiagnosticExcerpt.splits(source, start)) {
      start++;
    }
    let end: number = start + DiagnosticExcerpt.MAX_UNITS;
    if (end > source.length) {
      end = source.length;
    }
    if (DiagnosticExcerpt.splits(source, end)) {
      end--;
    }
    return new DiagnosticExcerpt(source.substring(start, end), start, end, source.length,
      start, source.length - end,
      range.startScalarOffset < start || range.endScalarOffset > end);
  }

  private static splits(source: string, offset: number): boolean {
    if (offset <= 0 || offset >= source.length) {
      return false;
    }
    const before: number = source.charCodeAt(offset - 1);
    const after: number = source.charCodeAt(offset);
    const beforeHigh: boolean = before >= 0xd800 && before <= 0xdbff;
    const afterLow: boolean = after >= 0xdc00 && after <= 0xdfff;
    return (beforeHigh && afterLow) || (before === 0x0d && after === 0x0a);
  }
}
