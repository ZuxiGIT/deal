// Source origin family — port of deal.semantic.ir.SourceOrigin / SourceSpan /
// AnchorId / SourceOriginKind. Pure copied origin metadata of a SemanticOp.

import { SemanticId, OpId } from './ids';
import { DiagnosticRange, RangeOrigin } from '../../diagnostics/range';

export class AnchorId implements SemanticId {
  readonly id: number;

  constructor(id: number) {
    if (id < 0) {
      throw new Error('id must be >= 0, got ' + id);
    }
    this.id = id;
  }

  toString(): string {
    return 'AnchorId(' + this.id + ')';
  }
}

export class SourceOriginKind {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly USER: SourceOriginKind = new SourceOriginKind('USER');
  static readonly SYNTHETIC: SourceOriginKind = new SourceOriginKind('SYNTHETIC');

  toString(): string {
    return this.name;
  }
}

export class SourceSpan {
  static readonly UNKNOWN_OFFSET: number = -1;

  readonly file: string;
  readonly startLine: number;
  readonly startColumn: number;
  readonly endLine: number;
  readonly endColumn: number;
  readonly startScalarOffset: number;
  readonly endScalarOffset: number;

  constructor(file: string, startLine: number, startColumn: number, endLine: number,
              endColumn: number, startScalarOffset?: number, endScalarOffset?: number) {
    const startOff = startScalarOffset === undefined ? SourceSpan.UNKNOWN_OFFSET : startScalarOffset;
    const endOff = endScalarOffset === undefined ? SourceSpan.UNKNOWN_OFFSET : endScalarOffset;
    if (file === null) {
      throw new Error('file must not be null');
    }
    if (startLine < 1) {
      throw new Error('startLine must be >= 1, got ' + startLine);
    }
    if (startColumn < 1) {
      throw new Error('startColumn must be >= 1, got ' + startColumn);
    }
    if (endLine < 1) {
      throw new Error('endLine must be >= 1, got ' + endLine);
    }
    if (endColumn < 1) {
      throw new Error('endColumn must be >= 1, got ' + endColumn);
    }
    if (endLine < startLine || (endLine === startLine && endColumn < startColumn)) {
      throw new Error('span must not be empty or reversed');
    }
    if (startOff !== SourceSpan.UNKNOWN_OFFSET && endOff !== SourceSpan.UNKNOWN_OFFSET
        && endOff < startOff) {
      throw new Error('scalar offsets must not be reversed');
    }
    this.file = file;
    this.startLine = startLine;
    this.startColumn = startColumn;
    this.endLine = endLine;
    this.endColumn = endColumn;
    this.startScalarOffset = startOff;
    this.endScalarOffset = endOff;
  }

  hasScalarOffsets(): boolean {
    return this.startScalarOffset !== SourceSpan.UNKNOWN_OFFSET
      && this.endScalarOffset !== SourceSpan.UNKNOWN_OFFSET;
  }

  range(): DiagnosticRange {
    if (!this.hasScalarOffsets()) {
      return DiagnosticRange.synthetic(this.file);
    }
    if (this.startLine === this.endLine && this.startColumn === this.endColumn
        && this.startScalarOffset === this.endScalarOffset) {
      return new DiagnosticRange(this.file, this.startLine, this.startColumn, this.startLine,
        this.startColumn, this.startScalarOffset, this.startScalarOffset, 0,
        RangeOrigin.SOURCE);
    }
    return new DiagnosticRange(this.file, this.startLine, this.startColumn, this.endLine,
      this.endColumn + 1, this.startScalarOffset, this.endScalarOffset,
      this.endScalarOffset - this.startScalarOffset, RangeOrigin.SOURCE);
  }

  toString(): string {
    return this.file + ':' + this.startLine + ':' + this.startColumn;
  }
}

export class SourceOrigin {
  readonly sourceId: string;
  readonly span: SourceSpan;
  readonly kind: SourceOriginKind;
  readonly anchorId: AnchorId;
  readonly parentOpId: OpId | null;

  constructor(sourceId: string, span: SourceSpan, kind: SourceOriginKind, anchorId: AnchorId,
              parentOpId: OpId | null) {
    if (sourceId === null) {
      throw new Error('sourceId must not be null');
    }
    if (span === null) {
      throw new Error('span must not be null');
    }
    if (kind === null) {
      throw new Error('kind must not be null');
    }
    if (anchorId === null) {
      throw new Error('anchorId must not be null');
    }
    this.sourceId = sourceId;
    this.span = span;
    this.kind = kind;
    this.anchorId = anchorId;
    this.parentOpId = parentOpId;
  }
}
