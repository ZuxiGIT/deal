// TemplateScalarMap — port of deal.parser.TemplateScalarMap: the scalar
// rebasing map of one template interpolation. All lookups clamp instead of
// throwing.

import { ScalarSourceCursor } from '../source/scalar-cursor';
import { Token } from '../lexer/token';

export class TemplateScalarMap {
  private baseLine: Int;
  private baseCol: Int;
  private templateTokenStartScalarOffset: Int;
  private expressionStartRawScalarIndex: Int;
  private expressionEndRawScalarIndex: Int;
  private rawLine: Int[];
  private rawColumn: Int[];

  constructor(raw: string, baseLine: Int, baseCol: Int, templateTokenStartScalarOffset: Int,
              expressionStartRawScalarIndex: Int, expressionEndRawScalarIndex: Int) {
    this.baseLine = baseLine;
    this.baseCol = baseCol;
    this.templateTokenStartScalarOffset = templateTokenStartScalarOffset;
    this.expressionStartRawScalarIndex = expressionStartRawScalarIndex;
    this.expressionEndRawScalarIndex = expressionEndRawScalarIndex > expressionStartRawScalarIndex
      ? expressionEndRawScalarIndex : expressionStartRawScalarIndex;

    const content = raw === null ? '' : raw;
    const total = ScalarSourceCursor.scalarCount(content);
    this.rawLine = [];
    this.rawColumn = [];
    const cursor = new ScalarSourceCursor(content);
    for (let i: Int = 0; i <= total; i++) {
      this.rawLine.push(baseLine + cursor.line() - 1);
      this.rawColumn.push(cursor.line() === 1 ? baseCol + cursor.column() : cursor.column());
      if (i < total) {
        cursor.advance();
      }
    }
  }

  sourceLine(): Int {
    return this.baseLine;
  }

  hasTemplateScalarOffsets(): boolean {
    return this.templateTokenStartScalarOffset >= 0;
  }

  expressionStartRawScalarIndexValue(): Int {
    return this.expressionStartRawScalarIndex;
  }

  decodedScalarCount(): Int {
    return this.expressionEndRawScalarIndex - this.expressionStartRawScalarIndex;
  }

  decodedToRawStart(decodedIndex: Int): Int {
    const count = this.decodedScalarCount();
    let d = decodedIndex < 0 ? 0 as Int : decodedIndex;
    if (d > count) {
      d = count;
    }
    return this.expressionStartRawScalarIndex + d;
  }

  decodedToRawEnd(decodedIndex: Int): Int {
    const maxIndex = this.decodedScalarCount() - 1 > 0 ? this.decodedScalarCount() - 1 : 0 as Int;
    let d = decodedIndex < 0 ? 0 as Int : decodedIndex;
    if (d > maxIndex) {
      d = maxIndex;
    }
    return this.expressionStartRawScalarIndex + d + 1;
  }

  sourceOffsetAtRawScalar(rawScalarIndex: Int): Int {
    if (!this.hasTemplateScalarOffsets()) {
      return Token.UNKNOWN_OFFSET;
    }
    return this.templateTokenStartScalarOffset + 1 + this.clampRaw(rawScalarIndex);
  }

  sourceLineAtRawScalar(rawScalarIndex: Int): Int {
    return this.rawLine[this.clampRaw(rawScalarIndex)];
  }

  sourceColumnAtRawScalar(rawScalarIndex: Int): Int {
    return this.rawColumn[this.clampRaw(rawScalarIndex)];
  }

  private clampRaw(rawScalarIndex: Int): Int {
    const maxIndex = this.rawLine.length - 1;
    let index = rawScalarIndex < 0 ? 0 as Int : rawScalarIndex;
    if (index > maxIndex) {
      index = maxIndex as Int;
    }
    return index;
  }

  static positionAt(raw: string, baseLine: Int, baseCol: Int, rawScalarIndex: Int): Int[] {
    const content = raw === null ? '' : raw;
    const total = ScalarSourceCursor.scalarCount(content);
    let index = rawScalarIndex < 0 ? 0 as Int : rawScalarIndex;
    if (index > total) {
      index = total;
    }
    const cursor = new ScalarSourceCursor(content);
    for (let i: Int = 0; i < index; i++) {
      cursor.advance();
    }
    const line = baseLine + cursor.line() - 1;
    const column = cursor.line() === 1 ? baseCol + cursor.column() : cursor.column();
    return [line, column];
  }
}
