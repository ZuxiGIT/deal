// ScalarSourceCursor — port of deal.source.ScalarSourceCursor.
//
// The single owner of decoded-Unicode-scalar position arithmetic: one code
// point is one scalar (a surrogate pair is one advance/column/offset, an
// unpaired surrogate is one recovery unit); LF/CRLF/CR line handling with the
// CRLF-two-scalars-one-line-break rule; lines/columns 1-based, scalar offsets
// 0-based. Never throws: advance at end returns -1, peek at end returns -1,
// reset with a null mark is a no-op.

export class ScalarPosition {
  readonly line: Int;
  readonly column: Int;
  readonly scalarOffset: Int;

  constructor(line: Int, column: Int, scalarOffset: Int) {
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
  readonly startLine: Int;
  readonly startColumn: Int;
  readonly endLine: Int;
  readonly endColumn: Int;
  readonly startScalarOffset: Int;
  readonly endScalarOffset: Int;

  constructor(startLine: Int, startColumn: Int, endLine: Int, endColumn: Int,
              startScalarOffset: Int, endScalarOffset: Int) {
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
  readonly line: Int;
  readonly column: Int;
  readonly scalarOffset: Int;
  readonly index: Int;

  constructor(line: Int, column: Int, scalarOffset: Int, index: Int) {
    this.line = line;
    this.column = column;
    this.scalarOffset = scalarOffset;
    this.index = index;
  }
}

export class ScalarSourceCursor {
  private source: string;
  private srcIndex: Int = 0;
  private srcLine: Int = 1;
  private srcColumn: Int = 1;
  private srcScalarOffset: Int = 0;

  constructor(source: string) {
    this.source = source === null ? '' : source;
  }

  position(): ScalarPosition {
    return new ScalarPosition(this.srcLine, this.srcColumn, this.srcScalarOffset);
  }

  line(): Int {
    return this.srcLine;
  }

  column(): Int {
    return this.srcColumn;
  }

  scalarOffset(): Int {
    return this.srcScalarOffset;
  }

  index(): Int {
    return this.srcIndex;
  }

  atEnd(): boolean {
    return this.srcIndex >= this.source.length;
  }

  peekScalar(): Int {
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

  advance(): Int {
    if (this.atEnd()) {
      return -1 as Int;
    }
    const scalar = this.peekScalar();
    if (scalar === 0x0A) {
      if (this.srcIndex > 0 && this.source.charCodeAt(this.srcIndex - 1) === 0x0D) {
        // CRLF continuation: the line break was counted at the '\r'.
      } else {
        this.srcLine++;
        this.srcColumn = 1;
      }
    } else if (scalar === 0x0D) {
      this.srcLine++;
      this.srcColumn = 1;
    } else {
      this.srcColumn++;
    }
    this.srcIndex = this.srcIndex + (scalar > 0xFFFF ? 2 as Int : 1 as Int);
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

  static scalarCount(s: string): Int {
    if (s === null) {
      return 0;
    }
    return ScalarSourceCursor.scalarCountRange(s, 0 as Int, s.length);
  }

  static scalarCountRange(s: string, from: Int, to: Int): Int {
    if (s === null) {
      return 0;
    }
    const len = s.length;
    let f = from < 0 ? 0 as Int : from;
    if (f > len) {
      f = len;
    }
    let t = to < 0 ? 0 as Int : to;
    if (t > len) {
      t = len;
    }
    let count: Int = 0;
    let i = f;
    while (i < t) {
      const c = s.charCodeAt(i);
      if (c >= 0xD800 && c <= 0xDBFF && i + 1 < t) {
        const next = s.charCodeAt(i + 1);
        if (next >= 0xDC00 && next <= 0xDFFF) {
          i += 2;
        } else {
          i += 1;
        }
      } else {
        i += 1;
      }
      count++;
    }
    return count;
  }
}
