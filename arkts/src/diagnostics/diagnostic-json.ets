import { CanonicalEntry, CanonicalJson, CanonicalValue } from '../semantic/ir/canonical-json';
import { CompilerDiagnostic } from './compiler-diagnostic';
import { DiagnosticCode } from './diagnostic-code';
import { DiagnosticClassification } from './diagnostic-classification';
import { DiagnosticEditOffer } from './diagnostic-edit-offer';
import { DiagnosticExcerpt } from './diagnostic-excerpt';
import {
  CycleContext, DiagnosticFacts, ExportContext, NameContext, ResolutionContext
} from './diagnostic-facts';
import { MissingSymbol } from './diagnostic-missing-symbol';
import { DiagnosticOccurrence, SnapshotKind } from './diagnostic-occurrence';
import { DiagnosticSourceBatch } from './diagnostic-source-batch';
import { OperationalDiagnostic } from './operational-diagnostic';
import { DiagnosticNote, DiagnosticRange, RangeOrigin } from './range';

class DiagnosticSnapshot {
  readonly file: string;
  readonly revision: string;
  readonly kind: string;

  constructor(file: string, revision: string, kind: string) {
    this.file = file;
    this.revision = revision;
    this.kind = kind;
  }
}

export class DiagnosticJson {
  private readonly projectRoot: string | null;
  private readonly files: Map<string, Object>[] = [];
  private readonly context: Map<string, Object>[] = [];
  private readonly fileIndexes: Map<string, number> = new Map<string, number>();
  private readonly current: Map<string, DiagnosticSnapshot> = new Map<string, DiagnosticSnapshot>();
  private primary: DiagnosticSnapshot | null = null;

  constructor(projectRoot: string | null, batch: DiagnosticSourceBatch | null) {
    this.projectRoot = projectRoot === null ? null : DiagnosticJson.normalize(projectRoot);
    if (batch !== null) {
      for (let i = 0; i < batch.sources.length; i++) {
        const source = batch.sources[i];
        this.current.set(source.file,
          new DiagnosticSnapshot(source.file, source.sourceRevision,
            DiagnosticJson.kind(source.snapshotKind)));
      }
    }
  }

  static encode(value: Object): string {
    return CanonicalJson.serializeText(DiagnosticJson.toCanonical(value));
  }

  private static toCanonical(value: Object): CanonicalValue {
    if (value === null || value === undefined) {
      return CanonicalJson.nullValue();
    }
    if (typeof value === 'string') {
      return CanonicalJson.str(value as string);
    }
    if (typeof value === 'boolean') {
      return CanonicalJson.bool(value as boolean);
    }
    if (typeof value === 'number') {
      return CanonicalJson.intValue(value as number);
    }
    if (Array.isArray(value)) {
      const items: CanonicalValue[] = [];
      const list: Object[] = value as Object[];
      for (let i = 0; i < list.length; i++) {
        items.push(DiagnosticJson.toCanonical(list[i]));
      }
      return CanonicalJson.arr(items);
    }
    if (value instanceof Map) {
      const entries: CanonicalEntry[] = [];
      (value as Map<string, Object>).forEach((item: Object, key: string) => {
        entries.push(CanonicalJson.e(key, DiagnosticJson.toCanonical(item)));
      });
      return CanonicalJson.obj(entries);
    }
    throw new Error('Unsupported diagnostic JSON value');
  }

  private static kind(snapshotKind: string): string {
    return snapshotKind === SnapshotKind.CURRENT_SOURCE ? 'current' : 'candidate';
  }

  private static fieldsObject(fields: Object[]): Map<string, Object> {
    const result: Map<string, Object> = new Map<string, Object>();
    for (let i = 0; i < fields.length; i += 2) {
      result.set(fields[i] as string, fields[i + 1]);
    }
    return result;
  }

  private static put(map: Map<string, Object>, key: string, value: Object | null): void {
    if (value === null || value === undefined) {
      return;
    }
    if (typeof value === 'string' && (value as string).length === 0) {
      return;
    }
    if (Array.isArray(value) && (value as Object[]).length === 0) {
      return;
    }
    if (value instanceof Map && (value as Map<string, Object>).size === 0) {
      return;
    }
    map.set(key, value);
  }

  private static normalize(file: string): string {
    const absolute: boolean = file.startsWith('/');
    const parts: string[] = file.split('/');
    const out: string[] = [];
    for (let i = 0; i < parts.length; i++) {
      const part: string = parts[i];
      if (part.length === 0 || part === '.') {
        continue;
      }
      if (part === '..') {
        if (out.length > 0 && out[out.length - 1] !== '..') {
          out.pop();
        } else if (!absolute) {
          out.push('..');
        }
      } else {
        out.push(part);
      }
    }
    return (absolute ? '/' : '') + out.join('/');
  }

  private path(file: string): string {
    let path: string = DiagnosticJson.normalize(file);
    if (this.projectRoot !== null && path.startsWith('/')
        && (this.projectRoot === '/' || path === this.projectRoot
          || path.startsWith(this.projectRoot + '/'))) {
      let relative: string = path.substring(this.projectRoot.length);
      if (relative.startsWith('/')) {
        relative = relative.substring(1);
      }
      path = relative;
    }
    return path;
  }

  private fileIndex(snapshot: DiagnosticSnapshot): number {
    const key: string = JSON.stringify([snapshot.file, snapshot.revision, snapshot.kind]);
    if (this.fileIndexes.has(key)) {
      return this.fileIndexes.get(key) as number;
    }
    const index: number = this.files.length;
    this.files.push(DiagnosticJson.fieldsObject([
      'file', this.path(snapshot.file),
      'revision', snapshot.revision,
      'snapshot', snapshot.kind
    ]));
    this.fileIndexes.set(key, index);
    return index;
  }

  location(range: DiagnosticRange | null): Map<string, Object> | null {
    if (range === null || range.file === null || range.file.length === 0) {
      return null;
    }
    const snapshot: DiagnosticSnapshot | undefined =
      this.primary !== null && this.primary.file === range.file
        ? this.primary : this.current.get(range.file);
    if (snapshot === undefined) {
      return null;
    }
    const value: Map<string, Object> = DiagnosticJson.fieldsObject([
      'file', this.fileIndex(snapshot),
      'at', [range.startLine, range.startColumn, range.endLine, range.endColumn]
    ]);
    if (range.hasScalarOffsets()) {
      value.set('offset', [range.startScalarOffset, range.endScalarOffset]);
    }
    if (range.origin === RangeOrigin.SYNTHETIC) {
      value.set('origin', 'synthetic');
    }
    return value;
  }

  compiler(diagnostics: CompilerDiagnostic[], failures: OperationalDiagnostic[],
           published: boolean | null): Map<string, Object> {
    const items: Map<string, Object>[] = [];
    const occurrences: (DiagnosticOccurrence | null)[] = [];
    for (let i = 0; i < diagnostics.length; i++) {
      const diagnostic: CompilerDiagnostic = diagnostics[i];
      items.push(this.diagnostic(diagnostic));
      occurrences.push(diagnostic.occurrence);
    }
    DiagnosticJson.linkCauses(items, occurrences);
    let status: string;
    if (failures.length !== 0) {
      status = 'failed';
    } else {
      let hasError: boolean = false;
      for (let i = 0; i < diagnostics.length; i++) {
        if (diagnostics[i].severity === 'error') {
          hasError = true;
          break;
        }
      }
      if (hasError) {
        status = 'rejected';
      } else if (published === null || published) {
        status = 'accepted';
      } else {
        status = 'failed';
      }
    }
    const report: Map<string, Object> = this.report(status, items);
    if (status === 'failed') {
      const entries: Map<string, Object>[] = [];
      for (let i = 0; i < failures.length; i++) {
        const failure: OperationalDiagnostic = failures[i];
        entries.push(DiagnosticJson.fieldsObject([
          'reason', failure.reason,
          'responsibility', failure.responsibility,
          'message', failure.message
        ]));
      }
      if (entries.length === 0) {
        entries.push(DiagnosticJson.fieldsObject([
          'reason', 'compilation.incomplete',
          'responsibility', 'COMPILER_CONTRACT',
          'message', 'Compilation did not complete publication'
        ]));
      }
      report.set('failures', entries);
    }
    return report;
  }

  private report(status: string, items: Map<string, Object>[]): Map<string, Object> {
    const result: Map<string, Object> = DiagnosticJson.fieldsObject([
      'version', 3,
      'status', status,
      'files', this.files,
      'diagnostics', items
    ]);
    DiagnosticJson.put(result, 'context', this.context);
    const order: Map<number, number> = new Map<number, number>();
    DiagnosticJson.reindexFiles(result, order);
    const ordered: Map<string, Object>[] = [];
    order.forEach((mappedIndex: number, originalIndex: number) => {
      ordered.push(this.files[originalIndex]);
    });
    result.set('files', ordered);
    return result;
  }

  private static reindexFiles(value: Object, order: Map<number, number>): void {
    if (value instanceof Map) {
      const map: Map<string, Object> = value as Map<string, Object>;
      const keys: string[] = [];
      map.forEach((item: Object, key: string) => {
        keys.push(key);
      });
      keys.sort((a: string, b: string): number => a < b ? -1 : (a > b ? 1 : 0));
      for (let i = 0; i < keys.length; i++) {
        const key: string = keys[i];
        const item: Object = map.get(key) as Object;
        if (key === 'file' && typeof item === 'number') {
          const index: number = item as number;
          if (!order.has(index)) {
            order.set(index, order.size);
          }
          map.set(key, order.get(index) as number);
        } else if (key !== 'files') {
          DiagnosticJson.reindexFiles(item, order);
        }
      }
    } else if (Array.isArray(value)) {
      const list: Object[] = value as Object[];
      for (let i = 0; i < list.length; i++) {
        DiagnosticJson.reindexFiles(list[i], order);
      }
    }
  }

  private static linkCauses(values: Map<string, Object>[],
                            occurrences: (DiagnosticOccurrence | null)[]): void {
    for (let i = 0; i < occurrences.length; i++) {
      const occurrence: DiagnosticOccurrence | null = occurrences[i];
      if (occurrence === null || occurrence.rootCauseId === null) {
        continue;
      }
      let match: number = -1;
      for (let j = 0; j < occurrences.length; j++) {
        const other: DiagnosticOccurrence | null = occurrences[j];
        if (j !== i && other !== null
            && occurrence.sourceRevision === other.sourceRevision
            && occurrence.snapshotKind === other.snapshotKind
            && occurrence.rootCauseId === other.occurrenceId) {
          if (match >= 0) {
            match = -1;
            break;
          }
          match = j;
        }
      }
      if (match >= 0) {
        values[i].set('cause', match);
      }
    }
  }

  private diagnostic(d: CompilerDiagnostic): Map<string, Object> {
    const registered: DiagnosticCode | null = DiagnosticCode.fromCode(d.code);
    const classification: DiagnosticClassification | null =
      registered === null ? null : registered.classification();
    return this.diagnosticFields(d.code, d.severity, d.message, d.range, classification,
      d.facts, d.notes, d.missingSymbols, d.excerpt, d.occurrence, d.editOffer());
  }

  private diagnosticFields(code: string, severity: string, message: string,
                           range: DiagnosticRange, classification: DiagnosticClassification | null,
                           facts: DiagnosticFacts, notes: DiagnosticNote[],
                           missing: MissingSymbol[], excerpt: DiagnosticExcerpt | null,
                           occurrence: DiagnosticOccurrence | null,
                           edit: DiagnosticEditOffer | null): Map<string, Object> {
    if (occurrence !== null) {
      occurrence.sourceRevisions.forEach((revision: string, file: string) => {
        this.current.set(file, new DiagnosticSnapshot(file, revision, 'current'));
      });
    }
    this.primary = occurrence !== null && range !== null && range.file.length !== 0
      ? new DiagnosticSnapshot(range.file, occurrence.sourceRevision,
        DiagnosticJson.kind(occurrence.snapshotKind))
      : null;
    const value: Map<string, Object> = DiagnosticJson.fieldsObject([
      'code', code,
      'severity', severity,
      'message', message,
      'responsibility', classification === null ? 'COMPILER_CONTRACT' : classification.responsibility
    ]);
    DiagnosticJson.put(value, 'range', this.location(range));
    DiagnosticJson.put(value, 'reason', facts.reason);
    DiagnosticJson.put(value, 'operation', facts.operation);
    DiagnosticJson.put(value, 'expected', facts.expected);
    DiagnosticJson.put(value, 'actual', facts.actual);
    DiagnosticJson.put(value, 'guidance', facts.guidance);
    DiagnosticJson.put(value, 'evidence', this.evidence(facts, missing));
    const difference = facts.languageDifference;
    if (difference !== null) {
      value.set('difference', DiagnosticJson.fieldsObject([
        'reference', difference.reference,
        'kind', difference.kind,
        'feature', difference.feature
      ]));
    }
    const noteItems: Map<string, Object>[] = [];
    for (let i = 0; i < notes.length; i++) {
      const note: DiagnosticNote = notes[i];
      const entry: Map<string, Object> = DiagnosticJson.fieldsObject(['message', note.message]);
      DiagnosticJson.put(entry, 'range', this.location(note.range));
      noteItems.push(entry);
    }
    DiagnosticJson.put(value, 'notes', noteItems);
    if (excerpt !== null && this.primary !== null) {
      const entry: Map<string, Object> = DiagnosticJson.fieldsObject([
        'file', this.fileIndex(this.primary),
        'start', excerpt.startScalarOffset,
        'text', excerpt.text
      ]);
      if (excerpt.primaryTruncated) {
        entry.set('primaryTruncated', true);
      }
      let index: number = -1;
      for (let i = 0; i < this.context.length; i++) {
        const retained: Map<string, Object> = this.context[i];
        if (retained.get('file') === entry.get('file')
            && retained.get('start') === entry.get('start')
            && retained.get('text') === entry.get('text')) {
          index = i;
          break;
        }
      }
      if (index < 0) {
        index = this.context.length;
        this.context.push(entry);
      } else if (excerpt.primaryTruncated) {
        this.context[index].set('primaryTruncated', true);
      }
      value.set('context', index);
    }
    if (edit !== null && this.primary !== null
        && edit.sourceRevision === this.primary.revision
        && edit.file === this.primary.file) {
      value.set('edit', DiagnosticJson.fieldsObject([
        'file', this.fileIndex(this.primary),
        'offset', [edit.startUtf16Offset, edit.endUtf16Offset],
        'expected', edit.expectedText,
        'text', edit.replacement
      ]));
    }
    this.primary = null;
    return value;
  }

  private evidence(facts: DiagnosticFacts, missing: MissingSymbol[]): Map<string, Object> {
    const evidence: Map<string, Object> = DiagnosticJson.fieldsObject([]);
    const path: Map<string, Object>[] = [];
    for (let i = 0; i < facts.path.length; i++) {
      const segment = facts.path[i];
      path.push(segment.kind === 'FIELD'
        ? DiagnosticJson.fieldsObject(['kind', 'FIELD', 'name', segment.name])
        : DiagnosticJson.fieldsObject(['kind', 'ARRAY_ELEMENT']));
    }
    DiagnosticJson.put(evidence, 'path', path);
    if (facts.mismatch !== null) {
      const mismatch = facts.mismatch;
      const entry: Map<string, Object> = DiagnosticJson.fieldsObject(['rule', mismatch.rule]);
      const components: Map<string, Object>[] = [];
      for (let i = 0; i < mismatch.path.length; i++) {
        const component = mismatch.path[i];
        components.push(component.kind === 'FUNCTION_PARAMETER'
          ? DiagnosticJson.fieldsObject(['kind', component.kind, 'index', component.index])
          : DiagnosticJson.fieldsObject(['kind', component.kind]));
      }
      DiagnosticJson.put(entry, 'path', components);
      if (mismatch.expected !== facts.expected) {
        DiagnosticJson.put(entry, 'expected', mismatch.expected);
      }
      if (mismatch.actual !== facts.actual) {
        DiagnosticJson.put(entry, 'actual', mismatch.actual);
      }
      if (mismatch.truncated) {
        entry.set('truncated', true);
      }
      evidence.set('mismatch', entry);
    }
    if (facts.call !== null) {
      const call = facts.call;
      const entry: Map<string, Object> = DiagnosticJson.fieldsObject([
        'callee', call.callee,
        'signature', call.signature,
        'argumentIndex', call.argumentIndex,
        'expectedCount', call.expectedCount,
        'actualCount', call.actualCount
      ]);
      DiagnosticJson.put(entry, 'parameterName', call.parameterName);
      DiagnosticJson.put(entry, 'declarationRange', this.location(call.declarationRange));
      DiagnosticJson.put(entry, 'parameterRange', this.location(call.parameterRange));
      evidence.set('call', entry);
    }
    if (facts.operator !== null) {
      const operator = facts.operator;
      const operands: Map<string, Object>[] = [];
      for (let i = 0; i < operator.operands.length; i++) {
        const operand = operator.operands[i];
        const entry: Map<string, Object> = DiagnosticJson.fieldsObject([
          'role', operand.role,
          'type', operand.type
        ]);
        DiagnosticJson.put(entry, 'range', this.location(operand.range));
        operands.push(entry);
      }
      const entry: Map<string, Object> = DiagnosticJson.fieldsObject([
        'token', operator.token,
        'operands', operands
      ]);
      DiagnosticJson.put(entry, 'acceptedCombinations', operator.acceptedCombinations);
      evidence.set('operator', entry);
    }
    if (facts.syntax !== null) {
      const syntax = facts.syntax;
      const entry: Map<string, Object> = DiagnosticJson.fieldsObject([
        'context', syntax.context,
        'foundKind', syntax.foundKind
      ]);
      DiagnosticJson.put(entry, 'expectedKinds', syntax.expectedKinds);
      DiagnosticJson.put(entry, 'lexeme', syntax.lexeme);
      if (syntax.truncated) {
        entry.set('truncated', true);
      }
      evidence.set('syntax', entry);
    }
    if (facts.names !== null) {
      const names: NameContext = facts.names;
      const candidates: Map<string, Object>[] = [];
      for (let i = 0; i < names.candidates.length; i++) {
        const candidate = names.candidates[i];
        const entry: Map<string, Object> = DiagnosticJson.fieldsObject([
          'name', candidate.name,
          'kind', candidate.kind,
          'type', candidate.type
        ]);
        DiagnosticJson.put(entry, 'declarationRange', this.location(candidate.declarationRange));
        candidates.push(entry);
      }
      const observations: Map<string, Object>[] = [];
      for (let i = 0; i < names.observations.length; i++) {
        const observation = names.observations[i];
        const entry: Map<string, Object> = DiagnosticJson.fieldsObject([
          'name', observation.name,
          'kind', observation.kind,
          'status', observation.status
        ]);
        DiagnosticJson.put(entry, 'declarationRange', this.location(observation.declarationRange));
        observations.push(entry);
      }
      const entry: Map<string, Object> = DiagnosticJson.fieldsObject([]);
      entry.set('candidates', DiagnosticJson.bounded(candidates, names.matchingCount));
      entry.set('observations', DiagnosticJson.bounded(observations, names.observationCount));
      evidence.set('names', entry);
    }
    if (facts.construction !== null) {
      const construction = facts.construction;
      const entry: Map<string, Object> = DiagnosticJson.fieldsObject([
        'className', construction.className,
        'provider', construction.provider
      ]);
      DiagnosticJson.put(entry, 'declarationRange', this.location(construction.declarationRange));
      DiagnosticJson.put(entry, 'fieldName', construction.fieldName);
      if (construction.optional !== null) {
        entry.set('optional', construction.optional);
      }
      DiagnosticJson.put(entry, 'fieldRange', this.location(construction.fieldRange));
      DiagnosticJson.put(entry, 'annotationRange', this.location(construction.annotationRange));
      evidence.set('construction', entry);
    }
    if (facts.exports !== null) {
      const exports: ExportContext = facts.exports;
      const entry: Map<string, Object> = DiagnosticJson.fieldsObject([
        'alias', exports.alias,
        'requested', exports.requested,
        'available', DiagnosticJson.bounded(exports.available, exports.availableCount)
      ]);
      DiagnosticJson.put(entry, 'importRange', this.location(exports.importRange));
      evidence.set('exports', entry);
    }
    if (facts.resolution !== null) {
      const resolution: ResolutionContext = facts.resolution;
      evidence.set('resolution', DiagnosticJson.fieldsObject([
        'specifier', resolution.specifier,
        'mode', resolution.mode,
        'attempted', DiagnosticJson.bounded(resolution.attempted, resolution.attemptedCount)
      ]));
    }
    if (facts.cycle !== null && facts.cycle.edges.length !== 0) {
      const cycle: CycleContext = facts.cycle;
      const edges: Map<string, Object>[] = [];
      for (let i = 0; i < cycle.edges.length; i++) {
        const edge = cycle.edges[i];
        const entry: Map<string, Object> = DiagnosticJson.fieldsObject([
          'from', edge.from,
          'to', edge.to
        ]);
        DiagnosticJson.put(entry, 'importRange', this.location(edge.importRange));
        edges.push(entry);
      }
      const entry: Map<string, Object> = DiagnosticJson.fieldsObject(['edges', edges]);
      if (cycle.truncated) {
        entry.set('omitted', cycle.edgeCount - cycle.edges.length);
      }
      evidence.set('cycle', entry);
    }
    if (facts.cause !== null) {
      const cause = facts.cause;
      const range: Map<string, Object> | null = this.location(cause.range);
      if (range !== null) {
        evidence.set('invalidation', DiagnosticJson.fieldsObject([
          'reason', cause.reason,
          'operation', cause.operation,
          'range', range,
          'previous', cause.previous
        ]));
      }
    }
    const missingItems: Map<string, Object>[] = [];
    for (let i = 0; i < missing.length; i++) {
      const symbol: MissingSymbol = missing[i];
      const entry: Map<string, Object> = DiagnosticJson.fieldsObject([
        'kind', symbol.kind,
        'name', symbol.name
      ]);
      DiagnosticJson.put(entry, 'namespace', symbol.namespace);
      DiagnosticJson.put(entry, 'constraints', symbol.constraints);
      missingItems.push(entry);
    }
    DiagnosticJson.put(evidence, 'missingSymbols', missingItems);
    return evidence;
  }

  private static bounded(values: Object[], total: number): Map<string, Object> {
    const value: Map<string, Object> = DiagnosticJson.fieldsObject(['items', values]);
    if (total > values.length) {
      value.set('omitted', total - values.length);
    }
    return value;
  }
}
