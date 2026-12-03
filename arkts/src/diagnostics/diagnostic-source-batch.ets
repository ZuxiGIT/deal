import { DiagnosticOccurrence } from './diagnostic-occurrence';

export class DiagnosticSource {
  readonly file: string;
  readonly sourceRevision: string;
  readonly snapshotKind: string;

  constructor(file: string, sourceRevision: string, snapshotKind: string) {
    if (file === null) {
      throw new Error('file');
    }
    if (sourceRevision === null) {
      throw new Error('sourceRevision');
    }
    if (snapshotKind === null) {
      throw new Error('snapshotKind');
    }
    this.file = file;
    this.sourceRevision = sourceRevision;
    this.snapshotKind = snapshotKind;
  }
}

export class DiagnosticSourceBatch {
  readonly batchRevision: string;
  readonly sources: DiagnosticSource[];

  constructor(batchRevision: string, sources: DiagnosticSource[]) {
    if (sources === null) {
      throw new Error('sources');
    }
    for (let i = 1; i < sources.length; i++) {
      if (!(sources[i - 1].file < sources[i].file)) {
        throw new Error('Source batch requires unique files in canonical order');
      }
    }
    if (DiagnosticSourceBatch.revision(sources) !== batchRevision) {
      throw new Error('Source batch revision differs from its snapshots');
    }
    this.batchRevision = batchRevision;
    this.sources = sources.slice();
  }

  static observed(texts: Map<string, string>): DiagnosticSourceBatch {
    const files: string[] = [];
    texts.forEach((text: string, file: string) => {
      files.push(file);
    });
    files.sort((a: string, b: string): number => a < b ? -1 : (a > b ? 1 : 0));
    const sources: DiagnosticSource[] = [];
    for (let i = 0; i < files.length; i++) {
      const file: string = files[i];
      sources.push(new DiagnosticSource(file,
        DiagnosticOccurrence.sourceRevision(file, texts.get(file) as string),
        'CURRENT_SOURCE'));
    }
    return new DiagnosticSourceBatch(DiagnosticSourceBatch.revision(sources), sources);
  }

  private static revision(sources: DiagnosticSource[]): string {
    let framed: string = '';
    for (let i = 0; i < sources.length; i++) {
      const source: DiagnosticSource = sources[i];
      const parts: string[] = [source.file, source.sourceRevision, source.snapshotKind];
      for (let p = 0; p < parts.length; p++) {
        framed += parts[p].length.toString() + ':' + parts[p];
      }
    }
    return DiagnosticOccurrence.sourceRevision('diagnostic-source-batch-v1', framed);
  }
}
