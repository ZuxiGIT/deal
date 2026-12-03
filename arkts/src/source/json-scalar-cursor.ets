import { ScalarPosition } from './scalar-cursor';

export class JsonCursorMark {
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

export class JsonScalarCursor {
  private source: string;
  private srcIndex: number = 0;
  private srcLine: number = 1;
  private srcColumn: number = 1;
  private srcScalarOffset: number = 0;

  constructor(source: string | null) {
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
      return -1;
    }
    const scalar = this.peekScalar();
    if (scalar === 0x0A) {
      if (!(this.srcIndex > 0 && this.source.charCodeAt(this.srcIndex - 1) === 0x0D)) {
        this.srcLine++;
        this.srcColumn = 1;
      }
    } else if (scalar === 0x0D) {
      this.srcLine++;
      this.srcColumn = 1;
    } else {
      this.srcColumn += JsonScalarCursor.charCount(scalar);
    }
    const units = JsonScalarCursor.charCount(scalar);
    this.srcIndex += units;
    this.srcScalarOffset += units;
    return scalar;
  }

  mark(): JsonCursorMark {
    return new JsonCursorMark(this.srcLine, this.srcColumn, this.srcScalarOffset, this.srcIndex);
  }

  reset(mark: JsonCursorMark | null): void {
    if (mark === null) {
      return;
    }
    this.srcLine = mark.line;
    this.srcColumn = mark.column;
    this.srcScalarOffset = mark.scalarOffset;
    this.srcIndex = mark.index;
  }

  static charCount(scalar: number): number {
    return scalar > 0xFFFF ? 2 : 1;
  }

  static scalarCount(s: string | null): number {
    return s === null ? 0 : s.length;
  }

  static scalarCountRange(s: string | null, from: number, to: number): number {
    if (s === null) {
      return 0;
    }
    const len = s.length;
    let f = from < 0 ? 0 : from;
    if (f > len) {
      f = len;
    }
    let t = to < 0 ? 0 : to;
    if (t > len) {
      t = len;
    }
    return t > f ? t - f : 0;
  }
}
