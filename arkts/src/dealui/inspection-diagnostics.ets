import { UiDiagnostic } from './diagnostic';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { DiagnosticNote, DiagnosticRange } from '../diagnostics/range';

export class InspectionRange {
  readonly file: string;
  readonly startLine: number;
  readonly startColumn: number;
  readonly endLine: number;
  readonly endColumn: number;
  readonly startScalarOffset?: number;
  readonly endScalarOffset?: number;
  readonly scalarLength?: number;
  readonly origin?: string;

  constructor(file: string, startLine: number, startColumn: number, endLine: number,
              endColumn: number, range: DiagnosticRange | null = null) {
    this.file = file;
    this.startLine = startLine;
    this.startColumn = startColumn;
    this.endLine = endLine;
    this.endColumn = endColumn;
    if (range !== null) {
      this.startScalarOffset = range.startScalarOffset;
      this.endScalarOffset = range.endScalarOffset;
      this.scalarLength = range.scalarLength;
      this.origin = range.origin.name;
    }
  }

  static compiler(range: DiagnosticRange): InspectionRange {
    return new InspectionRange(range.file, range.startLine, range.startColumn,
      range.endLine, range.endColumn, range);
  }
}

export class InspectionNote {
  readonly message: string;
  readonly range: InspectionRange | null;

  constructor(note: DiagnosticNote) {
    this.message = note.message;
    this.range = note.range === null ? null : InspectionRange.compiler(note.range);
  }
}

export class InspectionDiagnostic {
  readonly code: string;
  readonly severity: string;
  readonly message: string;
  readonly range: InspectionRange;
  readonly expected: string;
  readonly actual: string;
  readonly repairArtifact: string;
  readonly notes: InspectionNote[];

  constructor(code: string, severity: string, message: string, range: InspectionRange,
              expected: string, actual: string, repairArtifact: string,
              notes: InspectionNote[]) {
    this.code = code;
    this.severity = severity;
    this.message = message;
    this.range = range;
    this.expected = expected;
    this.actual = actual;
    this.repairArtifact = repairArtifact;
    this.notes = notes;
  }
}

export class InspectionDiagnostics {
  static readonly MAX_DIAGNOSTICS: number = 32;
  readonly diagnostics: InspectionDiagnostic[] = [];
  truncated: boolean = false;
  private readonly keys: Set<string> = new Set<string>();

  add(diagnostic: InspectionDiagnostic): void {
    const key = JSON.stringify(diagnostic);
    if (this.keys.has(key)) {
      return;
    }
    if (this.diagnostics.length >= InspectionDiagnostics.MAX_DIAGNOSTICS) {
      this.truncated = true;
      return;
    }
    this.keys.add(key);
    this.diagnostics.push(diagnostic);
  }

  ui(diagnostic: UiDiagnostic): void {
    this.add(new InspectionDiagnostic(diagnostic.code, 'error', diagnostic.message,
      new InspectionRange(diagnostic.file, diagnostic.line, diagnostic.column,
        diagnostic.endLine, diagnostic.endColumn), diagnostic.expected,
      diagnostic.actual, diagnostic.repairArtifact, []));
  }

  compiler(diagnostic: CompilerDiagnostic): void {
    this.add(new InspectionDiagnostic(diagnostic.code, diagnostic.severity,
      diagnostic.message, InspectionRange.compiler(diagnostic.range), '', '', '',
      diagnostic.notes.map((note: DiagnosticNote) => new InspectionNote(note))));
  }
}
