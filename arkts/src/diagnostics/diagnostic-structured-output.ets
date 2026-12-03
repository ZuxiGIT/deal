// DiagnosticStructuredOutput — port of deal.diagnostics.DiagnosticStructuredOutput:
// the canonical structured JSON diagnostic document (D8, version 1), byte-faithful.

import { CompilerDiagnostic } from './compiler-diagnostic';
import { DiagnosticNote, DiagnosticRange } from './range';
import { DiagnosticTransportV3 } from './diagnostic-transport-v3';
import { OperationalDiagnostic } from './operational-diagnostic';

export class DiagnosticStructuredOutput {
  static toV3Json(diagnostics: CompilerDiagnostic[] | null,
                  sources: Map<string, string> | null,
                  failures: OperationalDiagnostic[] | null,
                  published: boolean | null,
                  projectRoot?: string | null): string {
    return DiagnosticTransportV3.toCompilerJson(diagnostics, sources, failures, published, projectRoot);
  }

  private static jsonString(s: string): string {
    let sb = '"';
    for (let i = 0; i < s.length; i++) {
      const c = s.charAt(i);
      if (c === '"') {
        sb += '\\"';
      } else if (c === '\\') {
        sb += '\\\\';
      } else if (c === '\b') {
        sb += '\\b';
      } else if (c === '\f') {
        sb += '\\f';
      } else if (c === '\n') {
        sb += '\\n';
      } else if (c === '\r') {
        sb += '\\r';
      } else if (c === '\t') {
        sb += '\\t';
      } else if (c.charCodeAt(0) < 0x20) {
        const hex = c.charCodeAt(0).toString(16);
        sb += '\\u' + ('0000'.substring(0, 4 - hex.length)) + hex;
      } else {
        sb += c;
      }
    }
    sb += '"';
    return sb;
  }

  private static indent(sb: string, level: number): string {
    for (let i = 0; i < level; i++) {
      sb += '  ';
    }
    return sb;
  }

  private static appendRange(sb: string, range: DiagnosticRange, level: number): string {
    sb = DiagnosticStructuredOutput.indent(sb, level) + '"range": {\n';
    sb = DiagnosticStructuredOutput.indent(sb, level + 1) + '"file": '
      + DiagnosticStructuredOutput.jsonString(range.file) + ',\n';
    sb = DiagnosticStructuredOutput.indent(sb, level + 1) + '"startLine": '
      + range.startLine + ',\n';
    sb = DiagnosticStructuredOutput.indent(sb, level + 1) + '"startColumn": '
      + range.startColumn + ',\n';
    sb = DiagnosticStructuredOutput.indent(sb, level + 1) + '"endLine": '
      + range.endLine + ',\n';
    sb = DiagnosticStructuredOutput.indent(sb, level + 1) + '"endColumn": '
      + range.endColumn + ',\n';
    sb = DiagnosticStructuredOutput.indent(sb, level + 1) + '"startScalarOffset": '
      + range.startScalarOffset + ',\n';
    sb = DiagnosticStructuredOutput.indent(sb, level + 1) + '"endScalarOffset": '
      + range.endScalarOffset + ',\n';
    sb = DiagnosticStructuredOutput.indent(sb, level + 1) + '"scalarLength": '
      + range.scalarLength + ',\n';
    sb = DiagnosticStructuredOutput.indent(sb, level + 1) + '"origin": '
      + DiagnosticStructuredOutput.jsonString(range.origin.name) + '\n';
    sb = DiagnosticStructuredOutput.indent(sb, level) + '}';
    return sb;
  }

  private static appendNote(sb: string, note: DiagnosticNote, level: number,
                            last: boolean): string {
    sb = DiagnosticStructuredOutput.indent(sb, level) + '{\n';
    sb = DiagnosticStructuredOutput.indent(sb, level + 1) + '"message": '
      + DiagnosticStructuredOutput.jsonString(note.message) + ',\n';
    if (note.range === null) {
      sb = DiagnosticStructuredOutput.indent(sb, level + 1) + '"range": null\n';
    } else {
      sb = DiagnosticStructuredOutput.appendRange(sb, note.range as DiagnosticRange,
        level + 1) + '\n';
    }
    sb = DiagnosticStructuredOutput.indent(sb, level) + '}' + (last ? '\n' : ',\n');
    return sb;
  }

  private static appendNotes(sb: string, notes: DiagnosticNote[], level: number): string {
    sb = DiagnosticStructuredOutput.indent(sb, level) + '"notes": ';
    if (notes.length === 0) {
      sb += '[]\n';
      return sb;
    }
    sb += '[\n';
    for (let i = 0; i < notes.length; i++) {
      sb = DiagnosticStructuredOutput.appendNote(sb, notes[i], level + 1,
        i === notes.length - 1);
    }
    sb = DiagnosticStructuredOutput.indent(sb, level) + ']\n';
    return sb;
  }

  private static appendDiagnostic(sb: string, d: CompilerDiagnostic, last: boolean): string {
    sb = DiagnosticStructuredOutput.indent(sb, 2) + '{\n';
    sb = DiagnosticStructuredOutput.indent(sb, 3) + '"code": '
      + DiagnosticStructuredOutput.jsonString(d.code) + ',\n';
    sb = DiagnosticStructuredOutput.indent(sb, 3) + '"severity": '
      + DiagnosticStructuredOutput.jsonString(d.severity) + ',\n';
    sb = DiagnosticStructuredOutput.indent(sb, 3) + '"message": '
      + DiagnosticStructuredOutput.jsonString(d.message) + ',\n';
    sb = DiagnosticStructuredOutput.appendRange(sb, d.range, 3) + ',\n';
    sb = DiagnosticStructuredOutput.appendNotes(sb, d.notes, 3);
    sb = DiagnosticStructuredOutput.indent(sb, 2) + '}' + (last ? '\n' : ',\n');
    return sb;
  }

  static toJson(diagnostics: CompilerDiagnostic[] | null): string {
    const list: CompilerDiagnostic[] = diagnostics === null ? [] : diagnostics;
    let sb = '{\n  "version": 1,\n  "diagnostics": ';
    if (list.length === 0) {
      sb += '[]\n}';
      return sb;
    }
    sb += '[\n';
    for (let i = 0; i < list.length; i++) {
      sb = DiagnosticStructuredOutput.appendDiagnostic(sb, list[i], i === list.length - 1);
    }
    sb += '  ]\n}';
    return sb;
  }
}
