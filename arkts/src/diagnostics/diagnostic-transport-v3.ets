import { CompilerDiagnostic } from './compiler-diagnostic';
import { DiagnosticExcerpt } from './diagnostic-excerpt';
import { DiagnosticJson } from './diagnostic-json';
import { DiagnosticOccurrence } from './diagnostic-occurrence';
import { DiagnosticOrder } from './diagnostic-order';
import { DiagnosticSourceBatch } from './diagnostic-source-batch';
import { OperationalDiagnostic } from './operational-diagnostic';

export class DiagnosticTransportV3 {
  static accepted(): string {
    return DiagnosticJson.encode(new DiagnosticJson(null, null).compiler([], [], true));
  }

  static toCompilerJson(diagnostics: CompilerDiagnostic[] | null,
                        sources: Map<string, string> | null,
                        failures: OperationalDiagnostic[] | null,
                        published: boolean | null,
                        projectRoot?: string | null): string {
    const list: CompilerDiagnostic[] = diagnostics === null ? [] : diagnostics;
    const attached: CompilerDiagnostic[] = sources === null
      ? list : DiagnosticTransportV3.attach(list, sources);
    const prepared: CompilerDiagnostic[] = sources === null
      ? attached : DiagnosticOrder.canonical(attached);
    const batch: DiagnosticSourceBatch | null = sources === null
      ? null : DiagnosticSourceBatch.observed(sources);
    return DiagnosticJson.encode(
      new DiagnosticJson(projectRoot === undefined ? null : projectRoot, batch)
        .compiler(prepared, failures === null ? [] : failures, published));
  }

  static attach(diagnostics: CompilerDiagnostic[], sources: Map<string, string>): CompilerDiagnostic[] {
    const prepared: CompilerDiagnostic[] = [];
    for (let i = 0; i < diagnostics.length; i++) {
      const diagnostic: CompilerDiagnostic = diagnostics[i];
      const file: string = diagnostic.range.file;
      if (!sources.has(file)) {
        prepared.push(diagnostic);
        continue;
      }
      const source: string = sources.get(file) as string;
      let withSource: CompilerDiagnostic = diagnostic;
      if (withSource.excerpt === null) {
        withSource = withSource.withExcerpt(
          DiagnosticExcerpt.fromSource(file, source, withSource.range));
      }
      if (withSource.occurrence === null) {
        withSource = withSource.withOccurrence(
          DiagnosticOccurrence.fromSource(file, source, withSource));
      }
      prepared.push(withSource);
    }
    return prepared;
  }
}
