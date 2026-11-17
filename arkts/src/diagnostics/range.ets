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
  readonly startLine: Int;
  readonly startColumn: Int;
  readonly endLine: Int;
  readonly endColumn: Int;
  readonly startScalarOffset: Int;
  readonly endScalarOffset: Int;
  readonly scalarLength: Int;
  readonly origin: RangeOrigin;

  constructor(file: string, startLine: Int, startColumn: Int, endLine: Int,
              endColumn: Int, startScalarOffset: Int, endScalarOffset: Int,
              scalarLength: Int, origin: RangeOrigin) {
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
    return new DiagnosticRange(file === null ? '' : file,
      1 as Int, 1 as Int, 1 as Int, 1 as Int, 0 as Int, 0 as Int, 0 as Int, RangeOrigin.SYNTHETIC);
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
