import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { DiagnosticCode } from '../diagnostics/diagnostic-code';
import { DiagnosticExcerpt } from '../diagnostics/diagnostic-excerpt';
import {
  DiagnosticFacts, PathKind, PathSegment
} from '../diagnostics/diagnostic-facts';
import { DiagnosticOccurrence } from '../diagnostics/diagnostic-occurrence';
import { DiagnosticRange, RangeOrigin } from '../diagnostics/range';
import { DiagnosticTransportV3 } from '../diagnostics/diagnostic-transport-v3';
import {
  JsonFaultKind, JsonLexFault, JsonRangeLexResult, JsonRangeLexer, JsonRangeToken,
  JsonTokenKind
} from '../source/json-range-lexer';
import { JsonCursorMark, JsonScalarCursor } from '../source/json-scalar-cursor';
import { SourceScalarRange } from '../source/scalar-cursor';

export abstract class StrictJsonValue {
}

export class StrictStringVal extends StrictJsonValue {
  readonly value: string;

  constructor(value: string) {
    super();
    this.value = value;
  }
}

export class StrictNumberVal extends StrictJsonValue {
  readonly sourceText: string;

  constructor(sourceText: string) {
    super();
    this.sourceText = sourceText;
  }
}

export class StrictBoolVal extends StrictJsonValue {
  readonly value: boolean;

  constructor(value: boolean) {
    super();
    this.value = value;
  }
}

export class StrictNullVal extends StrictJsonValue {
}

export class StrictArrayVal extends StrictJsonValue {
  readonly elements: StrictJsonValue[];

  constructor(elements: StrictJsonValue[]) {
    super();
    this.elements = elements.slice();
  }
}

export class StrictObjectVal extends StrictJsonValue {
  readonly members: Map<string, StrictJsonValue>;

  constructor(members: Map<string, StrictJsonValue>) {
    super();
    const copy = new Map<string, StrictJsonValue>();
    members.forEach((value: StrictJsonValue, key: string) => {
      copy.set(key, value);
    });
    this.members = copy;
  }
}

export class StrictJsonDocument {
  readonly root: StrictJsonValue | null;
  private readonly valueRanges: Map<StrictJsonValue, SourceScalarRange>;

  constructor(root: StrictJsonValue | null,
              valueRanges: Map<StrictJsonValue, SourceScalarRange>) {
    this.root = root;
    const copy = new Map<StrictJsonValue, SourceScalarRange>();
    valueRanges.forEach((value: SourceScalarRange, key: StrictJsonValue) => {
      copy.set(key, value);
    });
    this.valueRanges = copy;
  }

  rangeOf(value: StrictJsonValue): SourceScalarRange | null {
    const range = this.valueRanges.get(value);
    return range === undefined ? null : range;
  }
}

export class ManifestString {
  readonly value: string;
  readonly sourceRange: SourceScalarRange | null;

  constructor(value: string, sourceRange: SourceScalarRange | null) {
    this.value = value;
    this.sourceRange = sourceRange;
  }
}

export class ExternalEntrySpec {
  readonly rawImportSpecifier: string;
  readonly declaration: ManifestString;
  readonly sourceRange: SourceScalarRange | null;

  constructor(rawImportSpecifier: string, declaration: ManifestString,
              sourceRange: SourceScalarRange | null) {
    this.rawImportSpecifier = rawImportSpecifier;
    this.declaration = declaration;
    this.sourceRange = sourceRange;
  }
}

export class ProjectManifest {
  readonly languageVersion: string;
  readonly moduleRoots: ManifestString[];
  readonly output: ManifestString | null;
  readonly backend: string;
  readonly stdlib: string;
  readonly dependencies: StrictObjectVal | null;
  readonly externals: Map<string, ExternalEntrySpec>;
  readonly ranges: Map<string, SourceScalarRange>;

  constructor(languageVersion: string, moduleRoots: ManifestString[],
              output: ManifestString | null, backend: string, stdlib: string,
              dependencies: StrictObjectVal | null,
              externals: Map<string, ExternalEntrySpec>,
              ranges: Map<string, SourceScalarRange>) {
    this.languageVersion = languageVersion;
    this.moduleRoots = moduleRoots.slice();
    this.output = output;
    this.backend = backend;
    this.stdlib = stdlib;
    this.dependencies = dependencies;
    const externalCopy = new Map<string, ExternalEntrySpec>();
    externals.forEach((value: ExternalEntrySpec, key: string) => {
      externalCopy.set(key, value);
    });
    this.externals = externalCopy;
    const rangeCopy = new Map<string, SourceScalarRange>();
    ranges.forEach((value: SourceScalarRange, key: string) => {
      rangeCopy.set(key, value);
    });
    this.ranges = rangeCopy;
  }
}

class ManifestDefect {
  readonly range: SourceScalarRange;
  readonly message: string;
  readonly facts: DiagnosticFacts;
  readonly relatedRange: SourceScalarRange | null;

  constructor(range: SourceScalarRange, message: string,
              facts?: DiagnosticFacts | null, relatedRange?: SourceScalarRange | null) {
    this.range = range;
    this.message = message;
    this.facts = facts === undefined || facts === null ? DiagnosticFacts.EMPTY : facts;
    this.relatedRange = relatedRange === undefined ? null : relatedRange;
  }
}

class StrictScan {
  readonly value: string;
  readonly defect: number[] | null;

  constructor(value: string, defect: number[] | null) {
    this.value = value;
    this.defect = defect;
  }
}

class StrictRootHolder {
  value: StrictJsonValue | null = null;
}

class ManifestFrame {
  readonly isObject: boolean;
  readonly role: string;
  readonly startRange: SourceScalarRange;
  readonly members: Map<string, StrictJsonValue>;
  readonly elements: StrictJsonValue[];
  readonly keys: Map<string, SourceScalarRange>;
  pendingKey: string | null = null;

  constructor(isObject: boolean, role: string, startRange: SourceScalarRange) {
    this.isObject = isObject;
    this.role = role;
    this.startRange = startRange;
    this.members = new Map<string, StrictJsonValue>();
    this.elements = [];
    this.keys = new Map<string, SourceScalarRange>();
  }
}

class ManifestRole {
  static readonly TOP_LEVEL: string = 'TOP_LEVEL';
  static readonly EXTERNALS_MAP: string = 'EXTERNALS_MAP';
  static readonly EXTERNALS_ENTRY: string = 'EXTERNALS_ENTRY';
  static readonly OPAQUE: string = 'OPAQUE';
}

class ScalarIndex {
  private readonly source: string;
  private readonly utf16: number[];
  private readonly line: number[];
  private readonly column: number[];

  constructor(source: string) {
    this.source = source;
    const total = source.length;
    this.utf16 = new Array<number>(total + 1);
    this.line = new Array<number>(total + 1);
    this.column = new Array<number>(total + 1);
    const cursor = new JsonScalarCursor(source);
    let i = 0;
    while (!cursor.atEnd()) {
      i = cursor.index();
      this.utf16[i] = i;
      this.line[i] = cursor.line();
      this.column[i] = cursor.column();
      if (JsonScalarCursor.charCount(cursor.peekScalar()) === 2) {
        this.utf16[i + 1] = i + 1;
        this.line[i + 1] = cursor.line();
        this.column[i + 1] = cursor.column() + 1;
      }
      cursor.advance();
    }
    i = cursor.index();
    this.utf16[i] = i;
    this.line[i] = cursor.line();
    this.column[i] = cursor.column();
  }

  slice(range: SourceScalarRange): string {
    return this.source.substring(this.utf16[range.startScalarOffset],
      this.utf16[range.endScalarOffset]);
  }

  range(startScalar: number, endScalar: number): SourceScalarRange {
    return new SourceScalarRange(this.line[startScalar], this.column[startScalar],
      this.line[endScalar], this.column[endScalar], startScalar, endScalar);
  }
}

export class ManifestBatchParseResult {
  readonly manifest: ProjectManifest | null;
  readonly failures: CompilerDiagnostic[];
  readonly file: string;
  readonly source: string;
  readonly sourceRevision: string;

  constructor(manifest: ProjectManifest | null, failures: CompilerDiagnostic[],
              file: string, source: string, sourceRevision: string) {
    if ((manifest !== null) === (failures.length !== 0)) {
      throw new Error('manifest requires no parse or validation failures');
    }
    this.manifest = manifest;
    this.failures = failures.slice();
    this.file = file;
    this.source = source;
    this.sourceRevision = sourceRevision;
  }

  toCompilerJson(published?: boolean | null): string {
    const sources = new Map<string, string>();
    sources.set(this.file, this.source);
    return DiagnosticTransportV3.toCompilerJson(this.failures, sources, [],
      published === undefined ? null : published, null);
  }
}

export class ManifestParseResult {
  readonly manifest: ProjectManifest | null;
  readonly failure: CompilerDiagnostic | null;
  readonly file: string;
  readonly source: string;
  readonly sourceRevision: string;

  constructor(manifest: ProjectManifest | null, failure: CompilerDiagnostic | null,
              file: string, source: string, sourceRevision: string) {
    if ((manifest !== null) === (failure !== null)) {
      throw new Error('exactly one of manifest and failure must be non-null');
    }
    this.manifest = manifest;
    this.failure = failure;
    this.file = file;
    this.source = source;
    this.sourceRevision = sourceRevision;
  }

  toCompilerJson(published?: boolean | null): string {
    const sources = new Map<string, string>();
    sources.set(this.file, this.source);
    const diagnostics: CompilerDiagnostic[] = this.failure === null ? [] : [this.failure];
    return DiagnosticTransportV3.toCompilerJson(diagnostics, sources, [],
      published === undefined ? null : published, null);
  }
}

export class StrictManifestParser {
  static readonly LANGUAGE_VERSION: string = '1.6';
  private static readonly STRICT_NUMBER: RegExp =
    new RegExp('^-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][+-]?[0-9]+)?$');
  private static readonly TOP_LEVEL_MEMBERS: Set<string> = new Set<string>([
    'languageVersion', 'moduleRoots', 'output', 'backend', 'stdlib',
    'dependencies', 'externals'
  ]);
  private static readonly EXTERNALS_ENTRY_MEMBERS: Set<string> = new Set<string>([
    'declaration'
  ]);

  static parse(manifestPath: string | null, strictlyDecodedText: string | null): ManifestParseResult {
    const batch = StrictManifestParser.parseInternal(manifestPath, strictlyDecodedText, false);
    return new ManifestParseResult(batch.manifest,
      batch.failures.length === 0 ? null : batch.failures[0],
      batch.file, batch.source, batch.sourceRevision);
  }

  static parseBatch(manifestPath: string | null,
                    strictlyDecodedText: string | null): ManifestBatchParseResult {
    return StrictManifestParser.parseInternal(manifestPath, strictlyDecodedText, true);
  }

  private static parseInternal(manifestPath: string | null,
                               strictlyDecodedText: string | null,
                               batch: boolean): ManifestBatchParseResult {
    const file = manifestPath === null ? '' : manifestPath;
    const source = strictlyDecodedText === null ? '' : strictlyDecodedText;
    const revision = DiagnosticOccurrence.sourceRevision(file, source);
    const lexed: JsonRangeLexResult = JsonRangeLexer.lex(source);
    const rootHolder = new StrictRootHolder();
    const valueRanges = new Map<StrictJsonValue, SourceScalarRange>();
    const tokenDefects: ManifestDefect[] = [];
    StrictManifestParser.walkTokens(source, lexed.orderedTokens, tokenDefects,
      rootHolder, valueRanges);
    const strictFaults: JsonLexFault[] = [];
    for (let i = 0; i < lexed.faults.length; i++) {
      if (lexed.faults[i].kind !== JsonFaultKind.INVALID_ESCAPE) {
        strictFaults.push(lexed.faults[i]);
      }
    }
    const first = StrictManifestParser.firstDefect(strictFaults, tokenDefects);
    if (first !== null) {
      let diagnostic = StrictManifestParser.e2010(file, first.message, first.range)
        .withFacts(first.facts);
      if (first.relatedRange !== null) {
        diagnostic = diagnostic.withNote('First member with this decoded key',
          StrictManifestParser.sourceRange(file, first.relatedRange));
      }
      return new ManifestBatchParseResult(null,
        [StrictManifestParser.withSource(file, source, diagnostic)], file, source, revision);
    }
    const document = new StrictJsonDocument(rootHolder.value, valueRanges);
    let outcome: ProjectConfigBatchOutcome;
    if (batch) {
      outcome = ProjectConfigValidator.validateBatch(document);
    } else {
      const single = ProjectConfigValidator.validate(document);
      outcome = new ProjectConfigBatchOutcome(single.manifest,
        single.failure === null ? [] : [single.failure]);
    }
    const failures: CompilerDiagnostic[] = [];
    for (let i = 0; i < outcome.failures.length; i++) {
      const failure = outcome.failures[i];
      const diagnostic = StrictManifestParser.e2010(file, failure.message, failure.anchorRange)
        .withFacts(failure.facts);
      failures.push(StrictManifestParser.withSource(file, source, diagnostic));
    }
    return new ManifestBatchParseResult(outcome.manifest, failures, file, source, revision);
  }

  private static withSource(file: string, source: string,
                            diagnostic: CompilerDiagnostic): CompilerDiagnostic {
    const retained = diagnostic.withExcerpt(
      DiagnosticExcerpt.fromSource(file, source, diagnostic.range));
    return retained.withOccurrence(
      DiagnosticOccurrence.fromSource(file, source, retained));
  }

  private static walkTokens(source: string, tokens: JsonRangeToken[],
                            defects: ManifestDefect[], rootHolder: StrictRootHolder,
                            valueRanges: Map<StrictJsonValue, SourceScalarRange>): void {
    const index = new ScalarIndex(source);
    const frames: ManifestFrame[] = [];
    for (let t = 0; t < tokens.length; t++) {
      const token = tokens[t];
      if (token.kind === JsonTokenKind.OBJECT_START) {
        frames.push(new ManifestFrame(true,
          StrictManifestParser.objectRole(frames), token.range));
      } else if (token.kind === JsonTokenKind.ARRAY_START) {
        frames.push(new ManifestFrame(false, ManifestRole.OPAQUE, token.range));
      } else if (token.kind === JsonTokenKind.KEY) {
        const top = frames.length === 0 ? null : frames[frames.length - 1];
        if (top === null || !top.isObject) {
          continue;
        }
        const scan = StrictManifestParser.strictScanString(index.slice(token.range));
        if (scan.defect !== null) {
          defects.push(new ManifestDefect(
            StrictManifestParser.tokenRange(index, token, scan.defect[0], scan.defect[1]),
            'deal.json: invalid JSON: invalid escape sequence in member key'));
        } else {
          const key = scan.value;
          const previous = top.keys.get(key);
          if (previous !== undefined) {
            defects.push(new ManifestDefect(token.range,
              "deal.json: duplicate member '" + key + "'",
              new DiagnosticFacts('config.duplicate-member', 'manifest.parse',
                'unique decoded member key', key,
                ['Choose the intended member value; no duplicate is silently preferred.']),
              previous));
          } else {
            top.keys.set(key, token.range);
            if (top.role === ManifestRole.TOP_LEVEL
                && !StrictManifestParser.TOP_LEVEL_MEMBERS.has(key)) {
              defects.push(new ManifestDefect(token.range,
                "deal.json: unknown member '" + key + "'"));
            } else if (top.role === ManifestRole.EXTERNALS_ENTRY
                && !StrictManifestParser.EXTERNALS_ENTRY_MEMBERS.has(key)) {
              defects.push(new ManifestDefect(token.range,
                "deal.json: unknown member '" + key + "' in externals entry"));
            }
          }
          top.pendingKey = key;
        }
      } else if (token.kind === JsonTokenKind.STRING) {
        const scan = StrictManifestParser.strictScanString(index.slice(token.range));
        if (scan.defect !== null) {
          defects.push(new ManifestDefect(
            StrictManifestParser.tokenRange(index, token, scan.defect[0], scan.defect[1]),
            'deal.json: invalid JSON: invalid escape sequence in string'));
        }
        StrictManifestParser.completeValue(frames, new StrictStringVal(scan.value),
          token.range, rootHolder, valueRanges);
      } else if (token.kind === JsonTokenKind.NUMBER) {
        const slice = index.slice(token.range);
        if (!StrictManifestParser.STRICT_NUMBER.test(slice)) {
          defects.push(new ManifestDefect(token.range,
            "deal.json: invalid JSON: number '" + slice
              + "' does not match the strict JSON grammar"));
        }
        StrictManifestParser.completeValue(frames, new StrictNumberVal(slice),
          token.range, rootHolder, valueRanges);
      } else if (token.kind === JsonTokenKind.TRUE) {
        if (index.slice(token.range) !== 'true') {
          defects.push(new ManifestDefect(token.range,
            "deal.json: invalid JSON: expected literal 'true'"));
        }
        StrictManifestParser.completeValue(frames, new StrictBoolVal(true),
          token.range, rootHolder, valueRanges);
      } else if (token.kind === JsonTokenKind.FALSE) {
        if (index.slice(token.range) !== 'false') {
          defects.push(new ManifestDefect(token.range,
            "deal.json: invalid JSON: expected literal 'false'"));
        }
        StrictManifestParser.completeValue(frames, new StrictBoolVal(false),
          token.range, rootHolder, valueRanges);
      } else if (token.kind === JsonTokenKind.NULL) {
        if (index.slice(token.range) !== 'null') {
          defects.push(new ManifestDefect(token.range,
            "deal.json: invalid JSON: expected literal 'null'"));
        }
        StrictManifestParser.completeValue(frames, new StrictNullVal(),
          token.range, rootHolder, valueRanges);
      } else if (token.kind === JsonTokenKind.OBJECT_END
          || token.kind === JsonTokenKind.ARRAY_END) {
        const closed = frames.length === 0 ? null : frames.pop() as ManifestFrame;
        if (closed === null) {
          continue;
        }
        const value: StrictJsonValue = closed.isObject
          ? new StrictObjectVal(closed.members)
          : new StrictArrayVal(closed.elements);
        StrictManifestParser.completeValue(frames, value,
          StrictManifestParser.span(closed.startRange, token.range), rootHolder, valueRanges);
      }
    }
  }

  private static objectRole(frames: ManifestFrame[]): string {
    if (frames.length === 0) {
      return ManifestRole.TOP_LEVEL;
    }
    const parent = frames[frames.length - 1];
    if (!parent.isObject) {
      return ManifestRole.OPAQUE;
    }
    if (parent.role === ManifestRole.TOP_LEVEL && parent.pendingKey === 'externals') {
      return ManifestRole.EXTERNALS_MAP;
    }
    if (parent.role === ManifestRole.EXTERNALS_MAP) {
      return ManifestRole.EXTERNALS_ENTRY;
    }
    return ManifestRole.OPAQUE;
  }

  private static completeValue(frames: ManifestFrame[], value: StrictJsonValue,
                               range: SourceScalarRange, rootHolder: StrictRootHolder,
                               valueRanges: Map<StrictJsonValue, SourceScalarRange>): void {
    if (frames.length === 0) {
      rootHolder.value = value;
    } else {
      const top = frames[frames.length - 1];
      if (top.isObject) {
        top.members.set(top.pendingKey === null ? '' : top.pendingKey, value);
        top.pendingKey = null;
      } else {
        top.elements.push(value);
      }
    }
    valueRanges.set(value, range);
  }

  private static span(start: SourceScalarRange, end: SourceScalarRange): SourceScalarRange {
    return new SourceScalarRange(start.startLine, start.startColumn,
      end.endLine, end.endColumn, start.startScalarOffset, end.endScalarOffset);
  }

  private static firstDefect(faults: JsonLexFault[],
                             tokenDefects: ManifestDefect[]): ManifestDefect | null {
    let faultIndex = 0;
    let defectIndex = 0;
    while (faultIndex < faults.length || defectIndex < tokenDefects.length) {
      const fault: JsonLexFault | null = faultIndex < faults.length
        ? faults[faultIndex] : null;
      const tokenDefect: ManifestDefect | null = defectIndex < tokenDefects.length
        ? tokenDefects[defectIndex] : null;
      if (fault === null) {
        return tokenDefect;
      }
      if (tokenDefect === null) {
        return StrictManifestParser.faultDefect(fault);
      }
      if (fault.range.startScalarOffset <= tokenDefect.range.startScalarOffset) {
        return StrictManifestParser.faultDefect(fault);
      }
      return tokenDefect;
    }
    return null;
  }

  private static faultDefect(fault: JsonLexFault): ManifestDefect {
    let message: string;
    if (fault.kind === JsonFaultKind.NON_STRICT_WHITESPACE) {
      message = 'deal.json: invalid JSON: non-strict JSON whitespace'
        + ' (only space, tab, LF, and CR are allowed between tokens)';
    } else if (fault.kind === JsonFaultKind.RAW_CONTROL_IN_STRING) {
      message = 'deal.json: invalid JSON: raw control character in string';
    } else if (fault.kind === JsonFaultKind.UNPAIRED_SURROGATE) {
      message = 'deal.json: invalid JSON: unpaired surrogate in string';
    } else {
      message = 'deal.json: invalid JSON: ' + fault.message;
    }
    return new ManifestDefect(fault.range, message);
  }

  private static strictScanString(slice: string): StrictScan {
    const cursor = new JsonScalarCursor(slice);
    let value = '';
    if (cursor.atEnd() || cursor.peekScalar() !== 0x22) {
      return new StrictScan('', null);
    }
    cursor.advance();
    while (!cursor.atEnd()) {
      const cp = cursor.peekScalar();
      if (cp === 0x22) {
        cursor.advance();
        return new StrictScan(value, null);
      }
      if (cp === 0x5C) {
        const escape = cursor.mark();
        cursor.advance();
        if (cursor.atEnd()) {
          return new StrictScan(value, [escape.scalarOffset, cursor.scalarOffset()]);
        }
        const escaped = cursor.peekScalar();
        if (escaped === 0x22) {
          cursor.advance();
          value += '"';
        } else if (escaped === 0x5C) {
          cursor.advance();
          value += '\\';
        } else if (escaped === 0x2F) {
          cursor.advance();
          value += '/';
        } else if (escaped === 0x62) {
          cursor.advance();
          value += '\b';
        } else if (escaped === 0x66) {
          cursor.advance();
          value += '\f';
        } else if (escaped === 0x6E) {
          cursor.advance();
          value += '\n';
        } else if (escaped === 0x72) {
          cursor.advance();
          value += '\r';
        } else if (escaped === 0x74) {
          cursor.advance();
          value += '\t';
        } else if (escaped === 0x75) {
          const unicode = StrictManifestParser.scanUnicodeEscape(cursor, escape, value);
          if (unicode.defect !== null) {
            return unicode;
          }
          value = unicode.value;
        } else {
          cursor.advance();
          return new StrictScan(value, [escape.scalarOffset, cursor.scalarOffset()]);
        }
        continue;
      }
      cursor.advance();
      value += StrictManifestParser.codePointText(cp);
    }
    return new StrictScan(value, null);
  }

  private static scanUnicodeEscape(cursor: JsonScalarCursor, escape: JsonCursorMark,
                                   value: string): StrictScan {
    cursor.advance();
    let unit = 0;
    for (let i = 0; i < 4; i++) {
      if (cursor.atEnd()) {
        return new StrictScan(value, [escape.scalarOffset, cursor.scalarOffset()]);
      }
      const hex = StrictManifestParser.hexValue(cursor.peekScalar());
      if (hex < 0) {
        cursor.advance();
        return new StrictScan(value, [escape.scalarOffset, cursor.scalarOffset()]);
      }
      cursor.advance();
      unit = (unit << 4) | hex;
    }
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      const escapeStart = escape.scalarOffset;
      const escapeEnd = escapeStart + 6;
      if (cursor.atEnd() || cursor.peekScalar() !== 0x5C) {
        return new StrictScan(value, [escapeStart, escapeEnd]);
      }
      cursor.advance();
      if (cursor.atEnd() || cursor.peekScalar() !== 0x75) {
        return new StrictScan(value, [escapeStart, escapeEnd]);
      }
      cursor.advance();
      let low = 0;
      for (let i = 0; i < 4; i++) {
        if (cursor.atEnd()) {
          return new StrictScan(value, [escapeStart, escapeEnd]);
        }
        const hex = StrictManifestParser.hexValue(cursor.peekScalar());
        if (hex < 0) {
          cursor.advance();
          return new StrictScan(value, [escapeStart, escapeEnd]);
        }
        cursor.advance();
        low = (low << 4) | hex;
      }
      if (low < 0xDC00 || low > 0xDFFF) {
        return new StrictScan(value, [escapeStart, escapeEnd]);
      }
      return new StrictScan(value
        + StrictManifestParser.codePointText(0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00)),
        null);
    }
    if (unit >= 0xDC00 && unit <= 0xDFFF) {
      return new StrictScan(value, [escape.scalarOffset, escape.scalarOffset + 6]);
    }
    return new StrictScan(value + String.fromCharCode(unit), null);
  }

  private static hexValue(cp: number): number {
    if (cp >= 0x30 && cp <= 0x39) {
      return cp - 0x30;
    }
    if (cp >= 0x61 && cp <= 0x66) {
      return cp - 0x61 + 10;
    }
    if (cp >= 0x41 && cp <= 0x46) {
      return cp - 0x41 + 10;
    }
    return -1;
  }

  private static tokenRange(index: ScalarIndex, token: JsonRangeToken,
                            sliceStart: number, sliceEnd: number): SourceScalarRange {
    const base = token.range.startScalarOffset;
    return index.range(base + sliceStart, base + sliceEnd);
  }

  private static codePointText(cp: number): string {
    if (cp <= 0xFFFF) {
      return String.fromCharCode(cp);
    }
    const value = cp - 0x10000;
    return String.fromCharCode(0xD800 + (value >> 10), 0xDC00 + (value & 0x3FF));
  }

  private static e2010(file: string, message: string,
                       range: SourceScalarRange): CompilerDiagnostic {
    return CompilerDiagnostic.error(DiagnosticCode.E2010, message,
      StrictManifestParser.sourceRange(file, range));
  }

  private static sourceRange(file: string, range: SourceScalarRange): DiagnosticRange {
    return new DiagnosticRange(file, range.startLine, range.startColumn,
      range.endLine, range.endColumn, range.startScalarOffset, range.endScalarOffset,
      range.endScalarOffset - range.startScalarOffset, RangeOrigin.SOURCE);
  }
}

export class ProjectConfigFailure {
  readonly message: string;
  readonly anchorRange: SourceScalarRange;
  readonly facts: DiagnosticFacts;

  constructor(message: string, anchorRange: SourceScalarRange, facts: DiagnosticFacts) {
    this.message = message;
    this.anchorRange = anchorRange;
    this.facts = facts;
  }
}

export class ProjectConfigOutcome {
  readonly manifest: ProjectManifest | null;
  readonly failure: ProjectConfigFailure | null;

  constructor(manifest: ProjectManifest | null, failure: ProjectConfigFailure | null) {
    if ((manifest !== null) === (failure !== null)) {
      throw new Error('exactly one of manifest and failure must be non-null');
    }
    this.manifest = manifest;
    this.failure = failure;
  }
}

export class ProjectConfigBatchOutcome {
  readonly manifest: ProjectManifest | null;
  readonly failures: ProjectConfigFailure[];

  constructor(manifest: ProjectManifest | null, failures: ProjectConfigFailure[]) {
    if ((manifest !== null) === (failures.length !== 0)) {
      throw new Error('manifest requires no validation failures');
    }
    this.manifest = manifest;
    this.failures = failures.slice();
  }
}

class ManifestValidation {
  private readonly document: StrictJsonDocument;
  private readonly root: StrictObjectVal;
  private readonly members: Map<string, StrictJsonValue>;
  private languageVersion: string | null = null;
  private backend: string = 'luajit';
  private moduleRoots: ManifestString[] = [];
  private output: ManifestString | null = null;
  private stdlib: string = StrictManifestParser.LANGUAGE_VERSION;
  private dependencies: StrictObjectVal | null = null;
  private externals: Map<string, ExternalEntrySpec> = new Map<string, ExternalEntrySpec>();

  constructor(document: StrictJsonDocument, root: StrictObjectVal) {
    this.document = document;
    this.root = root;
    this.members = root.members;
  }

  field(field: number, batch: boolean): ProjectConfigFailure[] {
    if (field === 0) {
      const failure = this.languageVersionField();
      return failure === null ? [] : [failure];
    }
    if (field === 1) {
      const failure = this.backendField();
      return failure === null ? [] : [failure];
    }
    if (field === 2) {
      return this.moduleRootsField(batch);
    }
    if (field === 3) {
      const failure = this.outputField();
      return failure === null ? [] : [failure];
    }
    if (field === 4) {
      const failure = this.stdlibField();
      return failure === null ? [] : [failure];
    }
    if (field === 5) {
      const failure = this.dependenciesField();
      return failure === null ? [] : [failure];
    }
    if (field === 6) {
      return this.externalsField(batch);
    }
    throw new Error('unknown manifest field');
  }

  private languageVersionField(): ProjectConfigFailure | null {
    const value = this.members.get('languageVersion');
    if (value === undefined) {
      return ProjectConfigValidator.constraintMember(
        "deal.json: missing required member 'languageVersion'",
        this.document.rangeOf(this.root) as SourceScalarRange,
        'config.required-member', 'languageVersion', 'string "1.6"', 'absent', null);
    }
    if (!(value instanceof StrictStringVal)) {
      return ProjectConfigValidator.constraintMember(
        'deal.json: \'languageVersion\' must be the JSON string "1.6"',
        this.document.rangeOf(value) as SourceScalarRange, 'config.value-kind',
        'languageVersion', 'string "1.6"', ProjectConfigValidator.observed(value), null);
    }
    if (value.value !== StrictManifestParser.LANGUAGE_VERSION) {
      return ProjectConfigValidator.constraintMember(
        'deal.json: \'languageVersion\' must be exactly "1.6", got: \'' + value.value + '\'',
        this.document.rangeOf(value) as SourceScalarRange, 'config.language-version',
        'languageVersion', '1.6', value.value, null);
    }
    this.languageVersion = value.value;
    return null;
  }

  private backendField(): ProjectConfigFailure | null {
    const value = this.members.get('backend');
    if (value === undefined) {
      return null;
    }
    if (!(value instanceof StrictStringVal)) {
      return ProjectConfigValidator.constraintMember(
        "deal.json: 'backend' must be a string",
        this.document.rangeOf(value) as SourceScalarRange, 'config.value-kind',
        'backend', 'string', ProjectConfigValidator.observed(value), 'luajit');
    }
    if (value.value !== 'luajit' && value.value !== 'jvm'
        && value.value !== 'js' && value.value !== 'llvm') {
      return ProjectConfigValidator.constraintMember(
        "deal.json: unsupported backend '" + value.value
          + "'. Supported backends: 'luajit', 'jvm', 'js', 'llvm'",
        this.document.rangeOf(value) as SourceScalarRange, 'config.backend',
        'backend', 'luajit | jvm | js | llvm', value.value, 'luajit');
    }
    this.backend = value.value;
    return null;
  }

  private moduleRootsField(batch: boolean): ProjectConfigFailure[] {
    const value = this.members.get('moduleRoots');
    if (value === undefined) {
      return [];
    }
    if (!(value instanceof StrictArrayVal)) {
      return [ProjectConfigValidator.constraintMember(
        "deal.json: 'moduleRoots' must be an array of relative strings",
        this.document.rangeOf(value) as SourceScalarRange, 'config.value-kind',
        'moduleRoots', 'array of relative path strings',
        ProjectConfigValidator.observed(value), null)];
    }
    const failures: ProjectConfigFailure[] = [];
    for (let i = 0; i < value.elements.length; i++) {
      const failure = this.moduleRoot(value.elements[i]);
      if (failure !== null) {
        failures.push(failure);
        if (!batch) {
          break;
        }
      }
    }
    return failures;
  }

  private moduleRoot(element: StrictJsonValue): ProjectConfigFailure | null {
    const range = this.document.rangeOf(element) as SourceScalarRange;
    if (!(element instanceof StrictStringVal)) {
      return ProjectConfigValidator.constraintMember(
        "deal.json: 'moduleRoots' entries must be strings", range,
        'config.value-kind', 'moduleRoots', 'relative path string',
        ProjectConfigValidator.observed(element), null);
    }
    const failure = ProjectConfigValidator.pathTextFailure("'moduleRoots' entry",
      element.value, range, ['moduleRoots']);
    if (failure !== null) {
      return failure;
    }
    if (element.value.startsWith('/')) {
      return ProjectConfigValidator.constraintMember(
        "deal.json: 'moduleRoots' entries must be relative paths, got: '"
          + element.value + "'", range, 'config.relative-path', 'moduleRoots',
        'relative path', element.value, null);
    }
    this.moduleRoots.push(new ManifestString(element.value, range));
    return null;
  }

  private outputField(): ProjectConfigFailure | null {
    const value = this.members.get('output');
    if (value === undefined) {
      return null;
    }
    if (!(value instanceof StrictStringVal)) {
      return ProjectConfigValidator.constraintMember(
        "deal.json: 'output' must be a non-empty string",
        this.document.rangeOf(value) as SourceScalarRange, 'config.value-kind',
        'output', 'non-empty path string', ProjectConfigValidator.observed(value), null);
    }
    const range = this.document.rangeOf(value) as SourceScalarRange;
    const failure = ProjectConfigValidator.pathTextFailure("'output'", value.value,
      range, ['output']);
    if (failure !== null) {
      return failure;
    }
    this.output = new ManifestString(value.value, range);
    return null;
  }

  private stdlibField(): ProjectConfigFailure | null {
    const value = this.members.get('stdlib');
    if (value === undefined) {
      return null;
    }
    if (!(value instanceof StrictStringVal)) {
      return ProjectConfigValidator.constraintMember(
        "deal.json: 'stdlib' must be a string",
        this.document.rangeOf(value) as SourceScalarRange, 'config.value-kind',
        'stdlib', 'string "1.6"', ProjectConfigValidator.observed(value), '1.6');
    }
    if (value.value !== StrictManifestParser.LANGUAGE_VERSION) {
      return ProjectConfigValidator.constraintMember(
        "deal.json: 'stdlib' must be exactly \"1.6\", got: '" + value.value + "'",
        this.document.rangeOf(value) as SourceScalarRange, 'config.stdlib-version',
        'stdlib', '1.6', value.value, '1.6');
    }
    this.stdlib = value.value;
    return null;
  }

  private dependenciesField(): ProjectConfigFailure | null {
    const value = this.members.get('dependencies');
    if (value === undefined) {
      return null;
    }
    if (!(value instanceof StrictObjectVal)) {
      return ProjectConfigValidator.constraintMember(
        "deal.json: 'dependencies' must be a JSON object",
        this.document.rangeOf(value) as SourceScalarRange, 'config.value-kind',
        'dependencies', 'object', ProjectConfigValidator.observed(value), null);
    }
    this.dependencies = value;
    return null;
  }

  private externalsField(batch: boolean): ProjectConfigFailure[] {
    const value = this.members.get('externals');
    if (value === undefined) {
      return [];
    }
    if (!(value instanceof StrictObjectVal)) {
      return [ProjectConfigValidator.constraintMember(
        "deal.json: 'externals' must be an object mapping import specifiers to entry objects",
        this.document.rangeOf(value) as SourceScalarRange, 'config.value-kind',
        'externals', 'object of declaration entries',
        ProjectConfigValidator.observed(value), null)];
    }
    const failures: ProjectConfigFailure[] = [];
    const entries: string[] = [];
    value.members.forEach((item: StrictJsonValue, key: string) => {
      entries.push(key);
    });
    for (let i = 0; i < entries.length; i++) {
      const specifier = entries[i];
      const failure = this.external(specifier,
        value.members.get(specifier) as StrictJsonValue);
      if (failure !== null) {
        failures.push(failure);
        if (!batch) {
          break;
        }
      }
    }
    return failures;
  }

  private external(specifier: string, value: StrictJsonValue): ProjectConfigFailure | null {
    const range = this.document.rangeOf(value) as SourceScalarRange;
    if (!ProjectConfigValidator.EXTERNAL_SPECIFIER.test(specifier)) {
      return ProjectConfigValidator.constraintPath(
        "deal.json: external specifier must contain non-empty '/'-separated ASCII name "
          + "components (letters, digits, '.', '_' or '-'), with an optional leading '/'",
        range, 'config.external-specifier', ['externals', specifier],
        'non-empty slash-separated ASCII name', specifier);
    }
    if (!(value instanceof StrictObjectVal)) {
      return ProjectConfigValidator.constraintPath(
        "deal.json: externals entry '" + specifier
          + "' must be an object with a 'declaration' string",
        range, 'config.value-kind', ['externals', specifier],
        'object with declaration string', ProjectConfigValidator.observed(value));
    }
    const declaration = value.members.get('declaration');
    const path = ['externals', specifier, 'declaration'];
    if (declaration === undefined) {
      return ProjectConfigValidator.constraintPath(
        "deal.json: externals entry '" + specifier
          + "' is missing required member 'declaration'",
        range, 'config.required-member', path, 'host declaration path string', 'absent');
    }
    const declarationRange = this.document.rangeOf(declaration) as SourceScalarRange;
    if (!(declaration instanceof StrictStringVal)) {
      return ProjectConfigValidator.constraintPath(
        "deal.json: externals entry '" + specifier + "': 'declaration' must be a string",
        declarationRange, 'config.value-kind', path, 'host declaration path string',
        ProjectConfigValidator.observed(declaration));
    }
    const failure = ProjectConfigValidator.pathTextFailure(
      "externals entry '" + specifier + "' declaration", declaration.value,
      declarationRange, path);
    if (failure !== null) {
      return failure;
    }
    if (!declaration.value.endsWith('.d.deal')) {
      return ProjectConfigValidator.constraintPath(
        "deal.json: externals entry '" + specifier
          + "': 'declaration' must be a host declaration file (.d.deal), got: '"
          + declaration.value + "'",
        declarationRange, 'config.declaration-suffix', path,
        'path ending in .d.deal', declaration.value);
    }
    this.externals.set(specifier, new ExternalEntrySpec(specifier,
      new ManifestString(declaration.value, declarationRange), range));
    return null;
  }

  manifest(): ProjectManifest {
    const ranges = new Map<string, SourceScalarRange>();
    const fields = ['languageVersion', 'backend', 'moduleRoots', 'output',
      'stdlib', 'dependencies', 'externals'];
    for (let i = 0; i < fields.length; i++) {
      const value = this.members.get(fields[i]);
      if (value !== undefined) {
        ranges.set(fields[i], this.document.rangeOf(value) as SourceScalarRange);
      }
    }
    return new ProjectManifest(this.languageVersion === null ? '' : this.languageVersion,
      this.moduleRoots, this.output, this.backend, this.stdlib, this.dependencies,
      this.externals, ranges);
  }
}

export class ProjectConfigValidator {
  private static readonly DOCUMENT_START: SourceScalarRange =
    new SourceScalarRange(1, 1, 1, 1, 0, 0);
  private static readonly EXTERNAL_SPECIFIER: RegExp =
    new RegExp('^/?[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$');

  static validate(document: StrictJsonDocument): ProjectConfigOutcome {
    const result = ProjectConfigValidator.validateInternal(document, false);
    return new ProjectConfigOutcome(result.manifest,
      result.failures.length === 0 ? null : result.failures[0]);
  }

  static validateBatch(document: StrictJsonDocument): ProjectConfigBatchOutcome {
    return ProjectConfigValidator.validateInternal(document, true);
  }

  private static validateInternal(document: StrictJsonDocument,
                                  batch: boolean): ProjectConfigBatchOutcome {
    if (document.root === null) {
      return new ProjectConfigBatchOutcome(null,
        [ProjectConfigValidator.constraintMember(
          "deal.json: missing required member 'languageVersion'",
          ProjectConfigValidator.DOCUMENT_START, 'config.required-member',
          'languageVersion', 'string "1.6"', 'absent', null)]);
    }
    const root = document.root;
    if (!(root instanceof StrictObjectVal)) {
      return new ProjectConfigBatchOutcome(null,
        [ProjectConfigValidator.constraintMember(
          'deal.json: manifest root must be a JSON object',
          document.rangeOf(root) as SourceScalarRange, 'config.root-kind', '',
          'object', ProjectConfigValidator.observed(root), null)]);
    }
    const walk = new ManifestValidation(document, root);
    const failures: ProjectConfigFailure[] = [];
    for (let field = 0; field < 7; field++) {
      const found = walk.field(field, batch);
      for (let i = 0; i < found.length; i++) {
        failures.push(found[i]);
      }
      if (!batch && found.length !== 0) {
        break;
      }
    }
    return new ProjectConfigBatchOutcome(
      failures.length === 0 ? walk.manifest() : null, failures);
  }

  private static pathTextFailure(what: string, value: string, range: SourceScalarRange,
                                 path: string[]): ProjectConfigFailure | null {
    if (value.length === 0) {
      return ProjectConfigValidator.constraintPath(
        'deal.json: ' + what + ' must be a non-empty string', range,
        'config.empty-path', path, 'non-empty path string', value);
    }
    if (ProjectConfigValidator.hasUnpairedSurrogate(value)) {
      return ProjectConfigValidator.constraintPath(
        'deal.json: ' + what + ' must be scalar-valid (no unpaired UTF-16 surrogates)',
        range, 'config.path-unicode', path, 'scalar-valid path string', value);
    }
    if (value.indexOf('\u0000') >= 0) {
      return ProjectConfigValidator.constraintPath(
        'deal.json: ' + what + ' must not contain NUL', range,
        'config.path-nul', path, 'NUL-free path string', value);
    }
    return null;
  }

  private static hasUnpairedSurrogate(value: string): boolean {
    for (let i = 0; i < value.length; i++) {
      const unit = value.charCodeAt(i);
      if (unit >= 0xD800 && unit <= 0xDBFF) {
        if (i + 1 >= value.length) {
          return true;
        }
        const next = value.charCodeAt(i + 1);
        if (next < 0xDC00 || next > 0xDFFF) {
          return true;
        }
        i++;
      } else if (unit >= 0xDC00 && unit <= 0xDFFF) {
        return true;
      }
    }
    return false;
  }

  private static observed(value: StrictJsonValue | null): string {
    if (value === null) {
      return 'absent';
    }
    if (value instanceof StrictStringVal) {
      return value.value;
    }
    if (value instanceof StrictNumberVal) {
      return value.sourceText;
    }
    if (value instanceof StrictBoolVal) {
      return value.value ? 'true' : 'false';
    }
    if (value instanceof StrictNullVal) {
      return 'null';
    }
    if (value instanceof StrictArrayVal) {
      return 'array';
    }
    return 'object';
  }

  static constraintMember(message: string, range: SourceScalarRange, reason: string,
                          member: string, expected: string, actual: string,
                          defaultValue: string | null): ProjectConfigFailure {
    const guidance: string[] = defaultValue === null ? []
      : ["When '" + member + "' is absent its default is '" + defaultValue
        + "'; an invalid explicit value is never replaced by that default."];
    const path: PathSegment[] = member.length === 0 ? []
      : [new PathSegment(PathKind.FIELD, member)];
    return new ProjectConfigFailure(message, range,
      new DiagnosticFacts(reason, 'manifest.validate', expected, actual, guidance, path));
  }

  static constraintPath(message: string, range: SourceScalarRange, reason: string,
                        path: string[], expected: string,
                        actual: string): ProjectConfigFailure {
    const segments: PathSegment[] = [];
    for (let i = 0; i < path.length; i++) {
      segments.push(new PathSegment(PathKind.FIELD, path[i]));
    }
    return new ProjectConfigFailure(message, range,
      new DiagnosticFacts(reason, 'manifest.validate', expected, actual, [], segments));
  }
}
