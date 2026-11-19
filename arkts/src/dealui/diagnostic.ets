// UiDiagnostic — port of deal.ui.UiDiagnostic: the Deal UI frontend's
// fail-closed diagnostic exception.

export class UiDiagnostic extends Error {
  readonly code: string;
  readonly file: string;
  readonly line: number;
  readonly column: number;
  readonly endLine: number;
  readonly endColumn: number;
  readonly expected: string;
  readonly actual: string;
  readonly repairArtifact: string;

  constructor(code: string, message: string, file: string, line: number,
              column: number, expected: string = '', actual: string = '',
              endLine?: number, endColumn?: number, repairArtifact: string = '') {
    super(message);
    this.name = 'UiDiagnostic';
    this.code = code;
    this.file = file;
    this.line = line;
    this.column = column;
    this.endLine = endLine === undefined ? line : endLine;
    this.endColumn = endColumn === undefined ? column : endColumn;
    this.expected = expected;
    this.actual = actual;
    this.repairArtifact = repairArtifact;
  }
}
