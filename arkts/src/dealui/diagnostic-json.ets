import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { DiagnosticExcerpt } from '../diagnostics/diagnostic-excerpt';
import { DiagnosticJson } from '../diagnostics/diagnostic-json';
import { DiagnosticOccurrence } from '../diagnostics/diagnostic-occurrence';
import { DiagnosticSourceBatch } from '../diagnostics/diagnostic-source-batch';
import { DiagnosticRange, RangeOrigin } from '../diagnostics/range';
import { UiDiagnostic } from './diagnostic';
import { uiResponsibility } from './repair-diagnostics';

// Match JVM UiDiagnosticJson's LF-based lookup over the exact observed UTF-16
// text; the UI positions are one-based with an inclusive end column.
function offset(source: string, line: number, column: number): number {
  if (line < 1 || column < 1) return -1;
  let at: number = 0;
  for (let n: number = 1; n < line; n++) {
    const next: number = source.indexOf('\n', at);
    if (next < 0) return -1;
    at = next + 1;
  }
  const end: number = source.indexOf('\n', at);
  const result: number = at + column - 1;
  return result <= (end < 0 ? source.length : end) ? result : -1;
}

function producer(d: UiDiagnostic, source: string | undefined): CompilerDiagnostic {
  let range: DiagnosticRange = DiagnosticRange.synthetic(d.file);
  if (source !== undefined) {
    const endColumn: number = d.endColumn + 1;
    const start: number = offset(source, d.line, d.column);
    const end: number = offset(source, d.endLine, endColumn);
    if (start >= 0 && end >= start) {
      range = new DiagnosticRange(d.file, d.line, d.column, d.endLine, endColumn,
        start, end, end - start, RangeOrigin.SOURCE);
    }
  }
  const result = new CompilerDiagnostic(d.code, 'error', d.message, range, [], [], d.facts());
  if (source === undefined) return result;
  return result.withOccurrence(DiagnosticOccurrence.fromSource(d.file, source, result))
    .withExcerpt(DiagnosticExcerpt.fromSource(d.file, source, range));
}

/** Project an observed UI rejection through the core v3 serializer, not a second wire format.
 * projectRoot must be null or an absolute POSIX path. Resolve relative roots
 * against the explicit invocation base before calling; this adapter has no cwd.
 */
export function uiDiagnosticToV3Json(diagnostic: UiDiagnostic, projectRoot: string | null = null): string {
  if (projectRoot !== null && !projectRoot.startsWith('/')) {
    throw new Error('UI diagnostic projectRoot must be absolute');
  }
  const sources: Map<string, string> = diagnostic.sources();
  const batch: CompilerDiagnostic[] = diagnostic.compilerDiagnostics();
  const diagnostics: CompilerDiagnostic[] = batch.length > 0
    ? batch : [producer(diagnostic, sources.get(diagnostic.file))];
  // The UI producer's sequence is authoritative, including repeats. Do not
  // use the project transport adapter, which sorts and deduplicates.
  const report: Map<string, Object> = new DiagnosticJson(projectRoot, DiagnosticSourceBatch.observed(sources))
    .compiler(diagnostics, [], null);
  const entries = report.get('diagnostics') as Map<string, Object>[];
  for (let i: number = 0; i < diagnostics.length; i++) {
    const responsibility: string | null = uiResponsibility(diagnostics[i].code);
    if (responsibility !== null) entries[i].set('responsibility', responsibility);
  }
  return DiagnosticJson.encode(report);
}
