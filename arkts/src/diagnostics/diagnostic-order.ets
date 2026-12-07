import { CompilerDiagnostic } from './compiler-diagnostic';
import { DiagnosticOccurrence } from './diagnostic-occurrence';

export class DiagnosticOrder {
  static canonical(diagnostics: CompilerDiagnostic[] | null): CompilerDiagnostic[] {
    if (diagnostics === null) {
      return [];
    }
    const ordered: CompilerDiagnostic[] = DiagnosticOrder.exactDistinct(diagnostics).slice();
    const indexes: number[] = [];
    for (let i = 0; i < ordered.length; i++) {
      indexes.push(i);
    }
    indexes.sort((a: number, b: number): number => {
      const compared: number = DiagnosticOrder.compare(ordered[a], ordered[b]);
      return compared !== 0 ? compared : a - b;
    });
    const sorted: CompilerDiagnostic[] = [];
    for (let i = 0; i < indexes.length; i++) {
      sorted.push(ordered[indexes[i]]);
    }
    return sorted;
  }

  static exactDistinct(diagnostics: CompilerDiagnostic[] | null): CompilerDiagnostic[] {
    if (diagnostics === null) {
      return [];
    }
    const result: CompilerDiagnostic[] = [];
    const seen: Set<string> = new Set<string>();
    for (let i = 0; i < diagnostics.length; i++) {
      const key: string = DiagnosticOrder.key(diagnostics[i]);
      if (!seen.has(key)) {
        seen.add(key);
        result.push(diagnostics[i]);
      }
    }
    return result;
  }

  private static key(diagnostic: CompilerDiagnostic): string {
    const excerpt = diagnostic.excerpt;
    const excerptKey: Object[] | null = excerpt === null ? null : [
      excerpt.text, excerpt.startScalarOffset, excerpt.endScalarOffset, excerpt.sourceLength,
      excerpt.omittedBefore, excerpt.omittedAfter, excerpt.primaryTruncated
    ];
    const occurrence = diagnostic.occurrence;
    let occurrenceKey: (Object | null)[] | null = null;
    if (occurrence !== null) {
      const files: string[] = [];
      occurrence.sourceRevisions.forEach((revision: string, file: string) => {
        files.push(file);
      });
      files.sort((a: string, b: string): number => a < b ? -1 : (a > b ? 1 : 0));
      const revisions: Object[] = [];
      for (let i = 0; i < files.length; i++) {
        revisions.push([files[i], occurrence.sourceRevisions.get(files[i])]);
      }
      occurrenceKey = [occurrence.sourceRevision, occurrence.occurrenceId,
        occurrence.rootCauseId, occurrence.snapshotKind, revisions];
    }
    return JSON.stringify([DiagnosticOccurrence.carrier(diagnostic), excerptKey, occurrenceKey]);
  }

  private static compare(a: CompilerDiagnostic, b: CompilerDiagnostic): number {
    const file: number = DiagnosticOrder.compareText(a.range.file, b.range.file);
    if (file !== 0) {
      return file;
    }
    const offset: number = a.range.startScalarOffset - b.range.startScalarOffset;
    if (offset !== 0) {
      return offset;
    }
    const line: number = a.range.startLine - b.range.startLine;
    if (line !== 0) {
      return line;
    }
    const column: number = a.range.startColumn - b.range.startColumn;
    if (column !== 0) {
      return column;
    }
    const code: number = DiagnosticOrder.compareText(a.code, b.code);
    if (code !== 0) {
      return code;
    }
    const message: number = DiagnosticOrder.compareText(a.message, b.message);
    if (message !== 0) {
      return message;
    }
    return DiagnosticOrder.compareText(a.severity, b.severity);
  }

  private static compareText(a: string, b: string): number {
    return a < b ? -1 : (a > b ? 1 : 0);
  }
}
