import { JsonCursorMark, JsonScalarCursor } from './json-scalar-cursor';
import { SourceScalarRange } from './scalar-cursor';

export class JsonTokenKind {
  static readonly OBJECT_START: string = 'OBJECT_START';
  static readonly OBJECT_END: string = 'OBJECT_END';
  static readonly ARRAY_START: string = 'ARRAY_START';
  static readonly ARRAY_END: string = 'ARRAY_END';
  static readonly KEY: string = 'KEY';
  static readonly STRING: string = 'STRING';
  static readonly NUMBER: string = 'NUMBER';
  static readonly TRUE: string = 'TRUE';
  static readonly FALSE: string = 'FALSE';
  static readonly NULL: string = 'NULL';
  static readonly COLON: string = 'COLON';
  static readonly COMMA: string = 'COMMA';
}

export class JsonFaultKind {
  static readonly UNEXPECTED_CHARACTER: string = 'UNEXPECTED_CHARACTER';
  static readonly EXPECTED_KEY: string = 'EXPECTED_KEY';
  static readonly EXPECTED_COLON: string = 'EXPECTED_COLON';
  static readonly EXPECTED_VALUE: string = 'EXPECTED_VALUE';
  static readonly EXPECTED_COMMA_OR_END: string = 'EXPECTED_COMMA_OR_END';
  static readonly EXPECTED_END: string = 'EXPECTED_END';
  static readonly INVALID_ESCAPE: string = 'INVALID_ESCAPE';
  static readonly UNPAIRED_SURROGATE: string = 'UNPAIRED_SURROGATE';
  static readonly TRAILING_CONTENT: string = 'TRAILING_CONTENT';
  static readonly NON_STRICT_WHITESPACE: string = 'NON_STRICT_WHITESPACE';
  static readonly RAW_CONTROL_IN_STRING: string = 'RAW_CONTROL_IN_STRING';
}

export class JsonRangeToken {
  readonly kind: string;
  readonly range: SourceScalarRange;
  readonly decodedValue: Object | null;

  constructor(kind: string, range: SourceScalarRange, decodedValue: Object | null) {
    this.kind = kind;
    this.range = range;
    this.decodedValue = decodedValue;
  }
}

export class JsonMemberRange {
  readonly path: string[];
  readonly keyText: string;
  readonly keyRange: SourceScalarRange;
  readonly valueRange: SourceScalarRange;
  readonly memberRange: SourceScalarRange;

  constructor(path: string[], keyText: string, keyRange: SourceScalarRange,
              valueRange: SourceScalarRange, memberRange: SourceScalarRange) {
    this.path = path.slice();
    this.keyText = keyText;
    this.keyRange = keyRange;
    this.valueRange = valueRange;
    this.memberRange = memberRange;
  }
}

export class JsonLexFault {
  readonly kind: string;
  readonly range: SourceScalarRange;
  readonly message: string;

  constructor(kind: string, range: SourceScalarRange, message: string) {
    this.kind = kind;
    this.range = range;
    this.message = message;
  }
}

export class JsonRangeLexResult {
  readonly orderedTokens: JsonRangeToken[];
  readonly members: JsonMemberRange[];
  readonly faults: JsonLexFault[];

  constructor(orderedTokens: JsonRangeToken[], members: JsonMemberRange[], faults: JsonLexFault[]) {
    this.orderedTokens = orderedTokens.slice();
    this.members = members.slice();
    this.faults = faults.slice();
  }
}

class JsonContext {
  readonly isObject: boolean;
  state: number;
  readonly pathPrefix: string[];
  keyText: string | null = null;
  keyRange: SourceScalarRange | null = null;
  readonly containerStart: SourceScalarRange;

  constructor(isObject: boolean, state: number, pathPrefix: string[],
              containerStart: SourceScalarRange) {
    this.isObject = isObject;
    this.state = state;
    this.pathPrefix = pathPrefix.slice();
    this.containerStart = containerStart;
  }
}

class JsonScan {
  static readonly OBJ_FIRST: number = 0;
  static readonly OBJ_KEY: number = 1;
  static readonly OBJ_COLON: number = 2;
  static readonly OBJ_VALUE: number = 3;
  static readonly OBJ_AFTER_VALUE: number = 4;
  static readonly ARR_FIRST: number = 5;
  static readonly ARR_VALUE: number = 6;
  static readonly ARR_AFTER_VALUE: number = 7;

  private readonly source: string;
  private readonly cursor: JsonScalarCursor;
  private readonly tokens: JsonRangeToken[] = [];
  private readonly members: JsonMemberRange[] = [];
  private readonly faults: JsonLexFault[] = [];
  private readonly stack: JsonContext[] = [];
  private rootDone: boolean = false;
  private stopped: boolean = false;

  constructor(source: string) {
    this.source = source;
    this.cursor = new JsonScalarCursor(source);
  }

  run(): JsonRangeLexResult {
    while (!this.stopped) {
      this.skipWhitespace();
      if (this.cursor.atEnd()) {
        this.handleEof();
        break;
      }
      if (this.stack.length === 0) {
        if (!this.rootDone) {
          this.expectValue();
        } else {
          const cp = this.cursor.peekScalar();
          if (JsonScan.isTokenStart(cp)) {
            this.fault(JsonFaultKind.TRAILING_CONTENT, this.zeroRange(),
              'trailing content after root value');
          } else {
            this.fault(JsonFaultKind.UNEXPECTED_CHARACTER, this.peekRange(),
              'unexpected character U+' + JsonScan.hex(cp) + ' after root value');
          }
          this.stopped = true;
        }
      } else {
        this.step();
      }
    }
    return new JsonRangeLexResult(this.tokens, this.members, this.faults);
  }

  private step(): void {
    const top = this.stack[this.stack.length - 1];
    const cp = this.cursor.peekScalar();
    if (top.isObject) {
      if (top.state === JsonScan.OBJ_FIRST) {
        if (cp === 0x7D) {
          this.closeContainer();
        } else {
          this.expectKey();
        }
        return;
      }
      if (top.state === JsonScan.OBJ_KEY) {
        this.expectKey();
        return;
      }
      if (top.state === JsonScan.OBJ_COLON) {
        if (cp === 0x3A) {
          this.emitSingle(JsonTokenKind.COLON);
          top.state = JsonScan.OBJ_VALUE;
        } else if (JsonScan.isTokenStart(cp)) {
          this.positionalFault(JsonFaultKind.EXPECTED_COLON, "expected ':'");
        } else {
          this.fault(JsonFaultKind.UNEXPECTED_CHARACTER, this.peekRange(),
            "expected ':', found U+" + JsonScan.hex(cp));
          this.stopped = true;
        }
        return;
      }
      if (top.state === JsonScan.OBJ_VALUE) {
        this.expectValue();
        return;
      }
      if (cp === 0x2C) {
        this.emitSingle(JsonTokenKind.COMMA);
        top.state = JsonScan.OBJ_KEY;
      } else if (cp === 0x7D) {
        this.closeContainer();
      } else {
        this.breakFault();
      }
    } else {
      if (top.state === JsonScan.ARR_FIRST) {
        if (cp === 0x5D) {
          this.closeContainer();
        } else {
          this.expectValue();
        }
        return;
      }
      if (top.state === JsonScan.ARR_VALUE) {
        this.expectValue();
        return;
      }
      if (cp === 0x2C) {
        this.emitSingle(JsonTokenKind.COMMA);
        top.state = JsonScan.ARR_VALUE;
      } else if (cp === 0x5D) {
        this.closeContainer();
      } else {
        this.breakFault();
      }
    }
  }

  private expectKey(): void {
    const cp = this.cursor.peekScalar();
    if (cp === 0x22) {
      const top = this.stack[this.stack.length - 1];
      const key = this.scanString(JsonTokenKind.KEY);
      top.keyText = key.decodedValue === null ? '' : key.decodedValue as string;
      top.keyRange = key.range;
      top.state = JsonScan.OBJ_COLON;
      return;
    }
    if (JsonScan.isTokenStart(cp)) {
      this.positionalFault(JsonFaultKind.EXPECTED_KEY, 'expected string key');
      return;
    }
    this.fault(JsonFaultKind.UNEXPECTED_CHARACTER, this.peekRange(),
      'expected string key, found U+' + JsonScan.hex(cp));
    this.stopped = true;
  }

  private expectValue(): void {
    const cp = this.cursor.peekScalar();
    if (cp === 0x7B || cp === 0x5B) {
      this.pushContainer(cp === 0x7B);
      return;
    }
    if (cp === 0x22) {
      const t = this.scanString(JsonTokenKind.STRING);
      this.afterValue(t.range);
      return;
    }
    if (cp === 0x74 || cp === 0x66) {
      this.afterValue(this.scanBoolean().range);
      return;
    }
    if (cp === 0x6E) {
      this.afterValue(this.scanNull().range);
      return;
    }
    if (JsonScan.isNumberStart(cp)) {
      const t = this.scanNumber();
      if (t.decodedValue === null) {
        this.fault(JsonFaultKind.EXPECTED_VALUE, t.range, 'number cannot be decoded');
        this.stopped = true;
      } else {
        this.afterValue(t.range);
      }
      return;
    }
    if (JsonScan.isTokenStart(cp)) {
      this.positionalFault(JsonFaultKind.EXPECTED_VALUE, 'expected value');
      return;
    }
    this.fault(JsonFaultKind.UNEXPECTED_CHARACTER, this.peekRange(),
      'expected value, found U+' + JsonScan.hex(cp));
    this.stopped = true;
  }

  private afterValue(valueRange: SourceScalarRange): void {
    if (this.stack.length === 0) {
      this.rootDone = true;
      return;
    }
    const top = this.stack[this.stack.length - 1];
    if (top.isObject) {
      const keyText = top.keyText === null ? '' : top.keyText;
      const keyRange = top.keyRange === null ? valueRange : top.keyRange;
      this.members.push(new JsonMemberRange(
        JsonScan.concat(top.pathPrefix, keyText), keyText, keyRange, valueRange,
        new SourceScalarRange(keyRange.startLine, keyRange.startColumn,
          valueRange.endLine, valueRange.endColumn,
          keyRange.startScalarOffset, valueRange.endScalarOffset)));
      top.state = JsonScan.OBJ_AFTER_VALUE;
    } else {
      top.state = JsonScan.ARR_AFTER_VALUE;
    }
  }

  private pushContainer(isObject: boolean): void {
    let prefix: string[];
    if (this.stack.length === 0) {
      prefix = [];
    } else {
      const top = this.stack[this.stack.length - 1];
      prefix = top.isObject
        ? JsonScan.concat(top.pathPrefix, top.keyText === null ? '' : top.keyText)
        : top.pathPrefix.slice();
    }
    const open = this.emitSingle(isObject ? JsonTokenKind.OBJECT_START : JsonTokenKind.ARRAY_START);
    this.stack.push(new JsonContext(isObject,
      isObject ? JsonScan.OBJ_FIRST : JsonScan.ARR_FIRST, prefix, open.range));
  }

  private closeContainer(): void {
    const top = this.stack.pop() as JsonContext;
    const close = this.emitSingle(top.isObject ? JsonTokenKind.OBJECT_END : JsonTokenKind.ARRAY_END);
    const valueRange = new SourceScalarRange(
      top.containerStart.startLine, top.containerStart.startColumn,
      close.range.endLine, close.range.endColumn,
      top.containerStart.startScalarOffset, close.range.endScalarOffset);
    this.afterValue(valueRange);
  }

  private completeContainerAtEof(): void {
    this.truncateInnermostContainer(false);
  }

  private truncateInnermostContainer(stopAtRoot: boolean): void {
    const top = this.stack.pop() as JsonContext;
    const e = this.cursor.mark();
    const valueRange = new SourceScalarRange(
      top.containerStart.startLine, top.containerStart.startColumn,
      e.line, e.column, top.containerStart.startScalarOffset, e.scalarOffset);
    if (this.stack.length === 0) {
      this.rootDone = true;
      if (stopAtRoot) {
        this.stopped = true;
      }
    } else {
      this.afterValue(valueRange);
    }
  }

  private breakFault(): void {
    const cp = this.cursor.peekScalar();
    if (JsonScan.isTokenStart(cp)) {
      this.fault(JsonFaultKind.EXPECTED_COMMA_OR_END, this.zeroRange(),
        "expected ',' or container end");
    } else {
      this.fault(JsonFaultKind.UNEXPECTED_CHARACTER, this.peekRange(),
        "expected ',' or container end, found U+" + JsonScan.hex(cp));
    }
    this.truncateInnermostContainer(true);
  }

  private positionalFault(kind: string, message: string): void {
    const t = this.scanAnyToken();
    this.fault(kind, t.range, message);
    this.stopped = true;
  }

  private handleEof(): void {
    while (this.stack.length > 0) {
      const top = this.stack[this.stack.length - 1];
      if (top.isObject) {
        if (top.state === JsonScan.OBJ_FIRST || top.state === JsonScan.OBJ_KEY) {
          this.fault(JsonFaultKind.EXPECTED_KEY, this.zeroRange(),
            'expected string key at end of input');
          return;
        }
        if (top.state === JsonScan.OBJ_COLON) {
          this.fault(JsonFaultKind.EXPECTED_COLON, this.zeroRange(),
            "expected ':' at end of input");
          return;
        }
        if (top.state === JsonScan.OBJ_VALUE) {
          const eof = this.zeroRange();
          this.fault(JsonFaultKind.EXPECTED_VALUE, eof, 'expected value at end of input');
          this.afterValue(eof);
          this.fault(JsonFaultKind.EXPECTED_END, this.zeroRange(), 'unclosed object');
          this.completeContainerAtEof();
          continue;
        }
        this.fault(JsonFaultKind.EXPECTED_END, this.zeroRange(), 'unclosed object');
        this.completeContainerAtEof();
      } else {
        if (top.state === JsonScan.ARR_FIRST || top.state === JsonScan.ARR_VALUE) {
          this.fault(JsonFaultKind.EXPECTED_VALUE, this.zeroRange(),
            'expected value at end of input');
          this.stack[this.stack.length - 1].state = JsonScan.ARR_AFTER_VALUE;
        }
        this.fault(JsonFaultKind.EXPECTED_END, this.zeroRange(), 'unclosed array');
        this.completeContainerAtEof();
      }
    }
  }

  private emitSingle(kind: string): JsonRangeToken {
    const s = this.cursor.mark();
    this.cursor.advance();
    const t = new JsonRangeToken(kind, this.range(s, this.cursor.mark()), null);
    this.tokens.push(t);
    return t;
  }

  private scanAnyToken(): JsonRangeToken {
    const cp = this.cursor.peekScalar();
    if (cp === 0x7B) {
      return this.emitSingle(JsonTokenKind.OBJECT_START);
    }
    if (cp === 0x7D) {
      return this.emitSingle(JsonTokenKind.OBJECT_END);
    }
    if (cp === 0x5B) {
      return this.emitSingle(JsonTokenKind.ARRAY_START);
    }
    if (cp === 0x5D) {
      return this.emitSingle(JsonTokenKind.ARRAY_END);
    }
    if (cp === 0x2C) {
      return this.emitSingle(JsonTokenKind.COMMA);
    }
    if (cp === 0x3A) {
      return this.emitSingle(JsonTokenKind.COLON);
    }
    if (cp === 0x22) {
      return this.scanString(JsonTokenKind.STRING);
    }
    if (cp === 0x74 || cp === 0x66) {
      return this.scanBoolean();
    }
    if (cp === 0x6E) {
      return this.scanNull();
    }
    return this.scanNumber();
  }

  private scanBoolean(): JsonRangeToken {
    const s = this.cursor.mark();
    const isTrue = this.source.startsWith('true', s.index);
    this.consumeBlindly(isTrue ? 4 : 5);
    const t = new JsonRangeToken(isTrue ? JsonTokenKind.TRUE : JsonTokenKind.FALSE,
      this.range(s, this.cursor.mark()), isTrue);
    this.tokens.push(t);
    return t;
  }

  private scanNull(): JsonRangeToken {
    const s = this.cursor.mark();
    this.consumeBlindly(4);
    const t = new JsonRangeToken(JsonTokenKind.NULL, this.range(s, this.cursor.mark()), null);
    this.tokens.push(t);
    return t;
  }

  private consumeBlindly(units: number): void {
    let target = this.cursor.index() + units;
    if (target > this.source.length) {
      target = this.source.length;
    }
    while (this.cursor.index() < target) {
      const cp = this.cursor.peekScalar();
      if (JsonScalarCursor.charCount(cp) === 2 && this.cursor.index() + 2 > target) {
        this.cursor.reset(new JsonCursorMark(this.cursor.line(), this.cursor.column() + 1,
          this.cursor.scalarOffset() + 1, this.cursor.index() + 1));
      } else {
        this.cursor.advance();
      }
    }
  }

  private scanNumber(): JsonRangeToken {
    const s = this.cursor.mark();
    if (!this.cursor.atEnd() && this.cursor.peekScalar() === 0x2D) {
      this.cursor.advance();
    }
    while (this.nextCharIsDigit()) {
      this.cursor.advance();
    }
    if (!this.cursor.atEnd() && this.cursor.peekScalar() === 0x2E) {
      this.cursor.advance();
      while (this.nextCharIsDigit()) {
        this.cursor.advance();
      }
    }
    if (!this.cursor.atEnd()) {
      const cp = this.cursor.peekScalar();
      if (cp === 0x65 || cp === 0x45) {
        this.cursor.advance();
        if (!this.cursor.atEnd()) {
          const sign = this.cursor.peekScalar();
          if (sign === 0x2B || sign === 0x2D) {
            this.cursor.advance();
          }
        }
        while (this.nextCharIsDigit()) {
          this.cursor.advance();
        }
      }
    }
    const e = this.cursor.mark();
    const num = this.source.substring(s.index, e.index);
    const decoded: Object | null = JsonScan.decodableNumber(num) ? num as Object : null;
    const t = new JsonRangeToken(JsonTokenKind.NUMBER, this.range(s, e), decoded);
    this.tokens.push(t);
    return t;
  }

  private nextCharIsDigit(): boolean {
    return !this.cursor.atEnd()
      && JsonScan.isDigitUnit(this.source.charCodeAt(this.cursor.index()));
  }

  private scanString(kind: string): JsonRangeToken {
    const s = this.cursor.mark();
    this.cursor.advance();
    let value: string = '';
    let closed: boolean = false;
    while (!this.cursor.atEnd()) {
      const cp = this.cursor.peekScalar();
      if (cp === 0x22) {
        this.cursor.advance();
        closed = true;
        break;
      }
      if (cp === 0x5C) {
        const esc = this.cursor.mark();
        this.cursor.advance();
        if (this.cursor.atEnd()) {
          break;
        }
        const escCp = this.cursor.peekScalar();
        if (escCp === 0x22) {
          this.cursor.advance();
          value += '"';
        } else if (escCp === 0x5C) {
          this.cursor.advance();
          value += '\\';
        } else if (escCp === 0x2F) {
          this.cursor.advance();
          value += '/';
        } else if (escCp === 0x6E) {
          this.cursor.advance();
          value += '\n';
        } else if (escCp === 0x72) {
          this.cursor.advance();
          value += '\r';
        } else if (escCp === 0x74) {
          this.cursor.advance();
          value += '\t';
        } else {
          this.cursor.advance();
          value += JsonScan.codePointText(escCp);
          this.fault(JsonFaultKind.INVALID_ESCAPE, this.range(esc, this.cursor.mark()),
            'invalid escape U+' + JsonScan.hex(escCp));
        }
        continue;
      }
      const cs = this.cursor.mark();
      this.cursor.advance();
      if (cp < 0x20) {
        this.fault(JsonFaultKind.RAW_CONTROL_IN_STRING, this.range(cs, this.cursor.mark()),
          'raw control character in string');
      }
      if (cp >= 0xD800 && cp <= 0xDFFF) {
        this.fault(JsonFaultKind.UNPAIRED_SURROGATE, this.range(cs, this.cursor.mark()),
          'unpaired surrogate in string');
      }
      value += JsonScan.codePointText(cp);
    }
    const t = new JsonRangeToken(kind, this.range(s, this.cursor.mark()), value);
    this.tokens.push(t);
    if (!closed) {
      this.fault(JsonFaultKind.EXPECTED_END, this.zeroRange(), 'unterminated string');
    }
    return t;
  }

  private skipWhitespace(): void {
    const s = this.cursor.mark();
    let nonStrict: boolean = false;
    while (!this.cursor.atEnd()) {
      const cp = this.cursor.peekScalar();
      if (!JsonScan.isJavaWhitespace(cp)) {
        break;
      }
      if (cp !== 0x20 && cp !== 0x09 && cp !== 0x0A && cp !== 0x0D) {
        nonStrict = true;
      }
      this.cursor.advance();
    }
    if (nonStrict) {
      this.fault(JsonFaultKind.NON_STRICT_WHITESPACE, this.range(s, this.cursor.mark()),
        'non-strict JSON whitespace skipped');
    }
  }

  private range(s: JsonCursorMark, e: JsonCursorMark): SourceScalarRange {
    return new SourceScalarRange(s.line, s.column, e.line, e.column,
      s.scalarOffset, e.scalarOffset);
  }

  private zeroRange(): SourceScalarRange {
    const m = this.cursor.mark();
    return this.range(m, m);
  }

  private peekRange(): SourceScalarRange {
    const s = this.cursor.mark();
    this.cursor.advance();
    const e = this.cursor.mark();
    this.cursor.reset(s);
    return this.range(s, e);
  }

  private fault(kind: string, range: SourceScalarRange, message: string): void {
    this.faults.push(new JsonLexFault(kind, range, message));
  }

  private static hex(cp: number): string {
    return cp.toString(16).toUpperCase();
  }

  private static concat(prefix: string[], key: string): string[] {
    const result: string[] = [];
    for (let i = 0; i < prefix.length; i++) {
      result.push(prefix[i]);
    }
    result.push(key);
    return result;
  }

  private static codePointText(cp: number): string {
    if (cp <= 0xFFFF) {
      return String.fromCharCode(cp);
    }
    const value = cp - 0x10000;
    return String.fromCharCode(0xD800 + (value >> 10), 0xDC00 + (value & 0x3FF));
  }

  private static isNumberStart(cp: number): boolean {
    return cp === 0x2D || cp === 0x2E || (cp < 0x10000 && JsonScan.isDigitUnit(cp));
  }

  private static isValueStart(cp: number): boolean {
    return cp === 0x7B || cp === 0x5B || cp === 0x22 || cp === 0x74 || cp === 0x66
      || cp === 0x6E || JsonScan.isNumberStart(cp);
  }

  private static isTokenStart(cp: number): boolean {
    return JsonScan.isValueStart(cp) || cp === 0x2C || cp === 0x3A
      || cp === 0x7D || cp === 0x5D;
  }

  private static isJavaWhitespace(cp: number): boolean {
    if (cp === 0x20 || cp === 0x09 || cp === 0x0A || cp === 0x0B || cp === 0x0C
        || cp === 0x0D) {
      return true;
    }
    if (cp >= 0x1C && cp <= 0x1F) {
      return true;
    }
    if (cp === 0x00A0 || cp === 0x2007 || cp === 0x202F) {
      return false;
    }
    return cp === 0x1680 || (cp >= 0x2000 && cp <= 0x200A)
      || cp === 0x2028 || cp === 0x2029 || cp === 0x205F || cp === 0x3000;
  }

  private static isDigitUnit(unit: number): boolean {
    const ranges: number[] = [
      0x0030, 0x0039, 0x0660, 0x0669, 0x06F0, 0x06F9, 0x07C0, 0x07C9,
      0x0966, 0x096F, 0x09E6, 0x09EF, 0x0A66, 0x0A6F, 0x0AE6, 0x0AEF,
      0x0B66, 0x0B6F, 0x0BE6, 0x0BEF, 0x0C66, 0x0C6F, 0x0CE6, 0x0CEF,
      0x0D66, 0x0D6F, 0x0DE6, 0x0DEF, 0x0E50, 0x0E59, 0x0ED0, 0x0ED9,
      0x0F20, 0x0F29, 0x1040, 0x1049, 0x1090, 0x1099, 0x17E0, 0x17E9,
      0x1810, 0x1819, 0x1946, 0x194F, 0x19D0, 0x19D9, 0x1A80, 0x1A89,
      0x1A90, 0x1A99, 0x1B50, 0x1B59, 0x1BB0, 0x1BB9, 0x1C40, 0x1C49,
      0x1C50, 0x1C59, 0xA620, 0xA629, 0xA8D0, 0xA8D9, 0xA900, 0xA909,
      0xA9D0, 0xA9D9, 0xA9F0, 0xA9F9, 0xAA50, 0xAA59, 0xABF0, 0xABF9,
      0xFF10, 0xFF19
    ];
    for (let i = 0; i < ranges.length; i += 2) {
      if (unit >= ranges[i] && unit <= ranges[i + 1]) {
        return true;
      }
    }
    return false;
  }

  private static decodableNumber(text: string): boolean {
    if (text.length === 0) {
      return false;
    }
    let i = 0;
    if (text.charAt(i) === '-' || text.charAt(i) === '+') {
      i++;
    }
    let digits = 0;
    while (i < text.length && JsonScan.isAsciiDigit(text.charCodeAt(i))) {
      i++;
      digits++;
    }
    if (i < text.length && text.charAt(i) === '.') {
      i++;
      while (i < text.length && JsonScan.isAsciiDigit(text.charCodeAt(i))) {
        i++;
        digits++;
      }
    }
    if (digits === 0) {
      return false;
    }
    if (i < text.length && (text.charAt(i) === 'e' || text.charAt(i) === 'E')) {
      i++;
      if (i < text.length && (text.charAt(i) === '+' || text.charAt(i) === '-')) {
        i++;
      }
      let exponentDigits = 0;
      while (i < text.length && JsonScan.isAsciiDigit(text.charCodeAt(i))) {
        i++;
        exponentDigits++;
      }
      if (exponentDigits === 0) {
        return false;
      }
    }
    return i === text.length;
  }

  private static isAsciiDigit(unit: number): boolean {
    return unit >= 0x30 && unit <= 0x39;
  }
}

export class JsonRangeLexer {
  static lex(json: string | null): JsonRangeLexResult {
    return new JsonScan(json === null ? '' : json).run();
  }
}
