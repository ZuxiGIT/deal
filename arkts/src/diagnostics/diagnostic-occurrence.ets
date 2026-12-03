import { CanonicalEntry, CanonicalJson, CanonicalValue } from '../semantic/ir/canonical-json';
import { CompilerDiagnostic } from './compiler-diagnostic';
import { MissingSymbol } from './diagnostic-missing-symbol';
import {
  CallContext, CauseContext, ConstructionContext, CycleContext, CycleEdge,
  DiagnosticFacts, ExportContext, LanguageDifference, LoweringContext, NameContext,
  NameCandidate, NameObservation, Operand, OperatorContext, PathSegment, ResolutionContext,
  SyntaxContext, SyntaxInsertion, ToolContext, ToolOutput, TypeComponent, TypeMismatch
} from './diagnostic-facts';
import { DiagnosticNote, DiagnosticRange, RangeOrigin } from './range';

export class SnapshotKind {
  static readonly CURRENT_SOURCE: string = 'CURRENT_SOURCE';
  static readonly REJECTED_CANDIDATE: string = 'REJECTED_CANDIDATE';
  static readonly REJECTED_PAYLOAD: string = 'REJECTED_PAYLOAD';
}

export class DiagnosticOccurrence {
  readonly sourceRevision: string;
  readonly occurrenceId: string;
  readonly rootCauseId: string | null;
  readonly snapshotKind: string;
  readonly sourceRevisions: Map<string, string>;

  constructor(sourceRevision: string, occurrenceId: string, rootCauseId: string | null,
              snapshotKind?: string, sourceRevisions?: Map<string, string>) {
    if (sourceRevision === null) {
      throw new Error('sourceRevision');
    }
    if (occurrenceId === null) {
      throw new Error('occurrenceId');
    }
    if (snapshotKind === null) {
      throw new Error('snapshotKind');
    }
    this.sourceRevision = sourceRevision;
    this.occurrenceId = occurrenceId;
    this.rootCauseId = rootCauseId;
    this.snapshotKind = snapshotKind === undefined ? SnapshotKind.CURRENT_SOURCE : snapshotKind;
    this.sourceRevisions = sourceRevisions === undefined ? new Map<string, string>() : new Map<string, string>(sourceRevisions);
  }

  withSourceRevisions(revisions: Map<string, string>): DiagnosticOccurrence {
    return new DiagnosticOccurrence(this.sourceRevision, this.occurrenceId, this.rootCauseId,
      this.snapshotKind, revisions);
  }

  withSnapshotKind(kind: string): DiagnosticOccurrence {
    return new DiagnosticOccurrence(this.sourceRevision, this.occurrenceId, this.rootCauseId,
      kind, this.sourceRevisions);
  }

  static fromSource(file: string, source: string, diagnostic: CompilerDiagnostic): DiagnosticOccurrence | null {
    if (file === null) {
      throw new Error('file');
    }
    if (source === null) {
      throw new Error('source');
    }
    if (diagnostic === null) {
      throw new Error('diagnostic');
    }
    if (file !== diagnostic.range.file) {
      return null;
    }
    const revision: string = DiagnosticOccurrence.sourceRevision(file, source);
    const carrier: string = DiagnosticOccurrence.carrier(diagnostic);
    const cause: CauseContext | null = diagnostic.facts.cause;
    let root: string | null = null;
    if (cause !== null && file === cause.range.file
        && cause.range.origin === RangeOrigin.SOURCE) {
      root = 'cause:' + DiagnosticOccurrence.digest([revision, cause.reason,
        cause.operation, cause.range.startScalarOffset.toString(),
        cause.range.endScalarOffset.toString()]);
    }
    return new DiagnosticOccurrence(revision, 'diagnostic:' + DiagnosticOccurrence.digest([revision, carrier]),
      root);
  }

  static carrier(diagnostic: CompilerDiagnostic): string {
    return CanonicalJson.serializeText(CanonicalJson.arr([
      CanonicalJson.str(diagnostic.code),
      CanonicalJson.str(diagnostic.severity),
      CanonicalJson.str(diagnostic.message),
      DiagnosticOccurrence.rangeValue(diagnostic.range),
      DiagnosticOccurrence.notesValue(diagnostic.notes),
      DiagnosticOccurrence.factsValue(diagnostic.facts),
      DiagnosticOccurrence.missingSymbolsValue(diagnostic.missingSymbols)
    ]));
  }

  static sourceRevision(file: string, source: string): string {
    if (file === null) {
      throw new Error('file');
    }
    if (source === null) {
      throw new Error('source');
    }
    return DiagnosticOccurrence.digest([file, source]);
  }

  private static digest(parts: string[]): string {
    const raw: number[] = [];
    for (let p = 0; p < parts.length; p++) {
      const part: string = parts[p];
      const length: number = part.length;
      raw.push((length >>> 24) & 0xff);
      raw.push((length >>> 16) & 0xff);
      raw.push((length >>> 8) & 0xff);
      raw.push(length & 0xff);
      for (let index = 0; index < length; index++) {
        const unit: number = part.charCodeAt(index);
        raw.push((unit >>> 8) & 0xff);
        raw.push(unit & 0xff);
      }
    }
    const bytes = new Uint8Array(raw.length);
    for (let i = 0; i < raw.length; i++) {
      bytes[i] = raw[i];
    }
    return DiagnosticOccurrence.sha256Hex(bytes);
  }

  private static sha256Hex(bytes: Uint8Array): string {
    const bitLen: number = bytes.length * 8;
    const total: number = bytes.length + 1 + ((55 - (bytes.length % 64) + 64) % 64) + 8;
    const padded = new Uint8Array(total);
    for (let i = 0; i < bytes.length; i++) {
      padded[i] = bytes[i];
    }
    padded[bytes.length] = 0x80;
    for (let i = 7; i >= 0; i--) {
      padded[total - 8 + (7 - i)] = Math.floor(bitLen / Math.pow(2, i * 8)) % 256;
    }
    const k: number[] = [
      0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
      0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
      0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
      0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
      0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
      0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ];
    const w: number[] = new Array<number>(64);
    let h0 = 0x6a09e667;
    let h1 = 0xbb67ae85;
    let h2 = 0x3c6ef372;
    let h3 = 0xa54ff53a;
    let h4 = 0x510e527f;
    let h5 = 0x9b05688c;
    let h6 = 0x1f83d9ab;
    let h7 = 0x5be0cd19;
    for (let off = 0; off < total; off += 64) {
      for (let i = 0; i < 16; i++) {
        w[i] = (padded[off + i * 4] * 16777216) + (padded[off + i * 4 + 1] * 65536)
          + (padded[off + i * 4 + 2] * 256) + padded[off + i * 4 + 3];
      }
      for (let i = 16; i < 64; i++) {
        const s0 = DiagnosticOccurrence.rotr(w[i - 15], 7) ^ DiagnosticOccurrence.rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
        const s1 = DiagnosticOccurrence.rotr(w[i - 2], 17) ^ DiagnosticOccurrence.rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) | 0;
      }
      let a = h0;
      let b = h1;
      let c = h2;
      let d = h3;
      let e = h4;
      let f = h5;
      let g = h6;
      let hh = h7;
      for (let i = 0; i < 64; i++) {
        const s1 = DiagnosticOccurrence.rotr(e, 6) ^ DiagnosticOccurrence.rotr(e, 11) ^ DiagnosticOccurrence.rotr(e, 25);
        const ch = (e & f) ^ (~e & g);
        const t1 = (hh + s1 + ch + k[i] + w[i]) | 0;
        const s0 = DiagnosticOccurrence.rotr(a, 2) ^ DiagnosticOccurrence.rotr(a, 13) ^ DiagnosticOccurrence.rotr(a, 22);
        const maj = (a & b) ^ (a & c) ^ (b & c);
        const t2 = (s0 + maj) | 0;
        hh = g;
        g = f;
        f = e;
        e = (d + t1) | 0;
        d = c;
        c = b;
        b = a;
        a = (t1 + t2) | 0;
      }
      h0 = (h0 + a) | 0;
      h1 = (h1 + b) | 0;
      h2 = (h2 + c) | 0;
      h3 = (h3 + d) | 0;
      h4 = (h4 + e) | 0;
      h5 = (h5 + f) | 0;
      h6 = (h6 + g) | 0;
      h7 = (h7 + hh) | 0;
    }
    return ('0000000' + (h0 >>> 0).toString(16)).slice(-8)
      + ('0000000' + (h1 >>> 0).toString(16)).slice(-8)
      + ('0000000' + (h2 >>> 0).toString(16)).slice(-8)
      + ('0000000' + (h3 >>> 0).toString(16)).slice(-8)
      + ('0000000' + (h4 >>> 0).toString(16)).slice(-8)
      + ('0000000' + (h5 >>> 0).toString(16)).slice(-8)
      + ('0000000' + (h6 >>> 0).toString(16)).slice(-8)
      + ('0000000' + (h7 >>> 0).toString(16)).slice(-8);
  }

  private static rotr(x: number, n: number): number {
    return ((x >>> n) | (x << (32 - n))) | 0;
  }

  private static cobj(fields: Object[]): CanonicalValue {
    const entries: CanonicalEntry[] = [];
    for (let i = 0; i < fields.length; i += 2) {
      entries.push(CanonicalJson.e(fields[i] as string, fields[i + 1] as CanonicalValue));
    }
    return CanonicalJson.obj(entries);
  }

  private static rangeValue(range: DiagnosticRange): CanonicalValue {
    return DiagnosticOccurrence.cobj([
      'file', CanonicalJson.str(range.file),
      'startLine', CanonicalJson.intValue(range.startLine),
      'startColumn', CanonicalJson.intValue(range.startColumn),
      'endLine', CanonicalJson.intValue(range.endLine),
      'endColumn', CanonicalJson.intValue(range.endColumn),
      'startScalarOffset', CanonicalJson.intValue(range.startScalarOffset),
      'endScalarOffset', CanonicalJson.intValue(range.endScalarOffset),
      'scalarLength', CanonicalJson.intValue(range.scalarLength),
      'origin', CanonicalJson.str(range.origin.name)
    ]);
  }

  private static notesValue(notes: DiagnosticNote[]): CanonicalValue {
    const items: CanonicalValue[] = [];
    for (let i = 0; i < notes.length; i++) {
      const note: DiagnosticNote = notes[i];
      items.push(DiagnosticOccurrence.cobj([
        'message', CanonicalJson.str(note.message),
        'range', note.range === null ? CanonicalJson.nullValue() : DiagnosticOccurrence.rangeValue(note.range)
      ]));
    }
    return CanonicalJson.arr(items);
  }

  private static missingSymbolsValue(missing: MissingSymbol[]): CanonicalValue {
    const items: CanonicalValue[] = [];
    for (let i = 0; i < missing.length; i++) {
      const symbol: MissingSymbol = missing[i];
      items.push(DiagnosticOccurrence.cobj([
        'kind', CanonicalJson.str(symbol.kind),
        'name', CanonicalJson.str(symbol.name),
        'namespace', CanonicalJson.str(symbol.namespace),
        'constraints', DiagnosticOccurrence.stringsValue(symbol.constraints)
      ]));
    }
    return CanonicalJson.arr(items);
  }

  private static stringsValue(values: string[]): CanonicalValue {
    const items: CanonicalValue[] = [];
    for (let i = 0; i < values.length; i++) {
      items.push(CanonicalJson.str(values[i]));
    }
    return CanonicalJson.arr(items);
  }

  private static rangeOrNull(range: DiagnosticRange | null): CanonicalValue {
    return range === null ? CanonicalJson.nullValue() : DiagnosticOccurrence.rangeValue(range);
  }

  private static factsValue(facts: DiagnosticFacts): CanonicalValue {
    const pathItems: CanonicalValue[] = [];
    for (let i = 0; i < facts.path.length; i++) {
      const segment: PathSegment = facts.path[i];
      pathItems.push(DiagnosticOccurrence.cobj([
        'kind', CanonicalJson.str(segment.kind),
        'name', CanonicalJson.str(segment.name)
      ]));
    }
    return DiagnosticOccurrence.cobj([
      'reason', CanonicalJson.str(facts.reason),
      'operation', CanonicalJson.str(facts.operation),
      'expected', CanonicalJson.str(facts.expected),
      'actual', CanonicalJson.str(facts.actual),
      'guidance', DiagnosticOccurrence.stringsValue(facts.guidance),
      'path', CanonicalJson.arr(pathItems),
      'call', DiagnosticOccurrence.callValue(facts.call),
      'operator', DiagnosticOccurrence.operatorValue(facts.operator),
      'mismatch', DiagnosticOccurrence.mismatchValue(facts.mismatch),
      'syntax', DiagnosticOccurrence.syntaxValue(facts.syntax),
      'names', DiagnosticOccurrence.namesValue(facts.names),
      'construction', DiagnosticOccurrence.constructionValue(facts.construction),
      'exports', DiagnosticOccurrence.exportsValue(facts.exports),
      'resolution', DiagnosticOccurrence.resolutionValue(facts.resolution),
      'cycle', DiagnosticOccurrence.cycleValue(facts.cycle),
      'tool', DiagnosticOccurrence.toolValue(facts.tool),
      'lowering', DiagnosticOccurrence.loweringValue(facts.lowering),
      'cause', DiagnosticOccurrence.causeValue(facts.cause),
      'languageDifference', DiagnosticOccurrence.differenceValue(facts.languageDifference)
    ]);
  }

  private static callValue(call: CallContext | null): CanonicalValue {
    if (call === null) {
      return CanonicalJson.nullValue();
    }
    return DiagnosticOccurrence.cobj([
      'callee', CanonicalJson.str(call.callee),
      'signature', CanonicalJson.str(call.signature),
      'declarationRange', DiagnosticOccurrence.rangeOrNull(call.declarationRange),
      'argumentIndex', CanonicalJson.intValue(call.argumentIndex),
      'parameterName', CanonicalJson.str(call.parameterName),
      'expectedCount', CanonicalJson.intValue(call.expectedCount),
      'actualCount', CanonicalJson.intValue(call.actualCount),
      'parameterRange', DiagnosticOccurrence.rangeOrNull(call.parameterRange)
    ]);
  }

  private static operatorValue(operator: OperatorContext | null): CanonicalValue {
    if (operator === null) {
      return CanonicalJson.nullValue();
    }
    const operands: CanonicalValue[] = [];
    for (let i = 0; i < operator.operands.length; i++) {
      const operand: Operand = operator.operands[i];
      operands.push(DiagnosticOccurrence.cobj([
        'role', CanonicalJson.str(operand.role),
        'type', CanonicalJson.str(operand.type),
        'range', DiagnosticOccurrence.rangeValue(operand.range)
      ]));
    }
    return DiagnosticOccurrence.cobj([
      'token', CanonicalJson.str(operator.token),
      'operands', CanonicalJson.arr(operands),
      'acceptedCombinations', DiagnosticOccurrence.stringsValue(operator.acceptedCombinations)
    ]);
  }

  private static mismatchValue(mismatch: TypeMismatch | null): CanonicalValue {
    if (mismatch === null) {
      return CanonicalJson.nullValue();
    }
    const path: CanonicalValue[] = [];
    for (let i = 0; i < mismatch.path.length; i++) {
      const component: TypeComponent = mismatch.path[i];
      path.push(DiagnosticOccurrence.cobj([
        'kind', CanonicalJson.str(component.kind),
        'index', CanonicalJson.intValue(component.index)
      ]));
    }
    return DiagnosticOccurrence.cobj([
      'rule', CanonicalJson.str(mismatch.rule),
      'path', CanonicalJson.arr(path),
      'expected', CanonicalJson.str(mismatch.expected),
      'actual', CanonicalJson.str(mismatch.actual),
      'truncated', CanonicalJson.bool(mismatch.truncated)
    ]);
  }

  private static syntaxValue(syntax: SyntaxContext | null): CanonicalValue {
    if (syntax === null) {
      return CanonicalJson.nullValue();
    }
    const insertion: SyntaxInsertion | null = syntax.insertion;
    return DiagnosticOccurrence.cobj([
      'context', CanonicalJson.str(syntax.context),
      'expectedKinds', DiagnosticOccurrence.stringsValue(syntax.expectedKinds),
      'foundKind', CanonicalJson.str(syntax.foundKind),
      'lexeme', CanonicalJson.str(syntax.lexeme),
      'lexemeLength', CanonicalJson.intValue(syntax.lexemeLength),
      'truncated', CanonicalJson.bool(syntax.truncated),
      'insertion', insertion === null ? CanonicalJson.nullValue() :
        DiagnosticOccurrence.cobj([
          'utf16Offset', CanonicalJson.intValue(insertion.utf16Offset),
          'text', CanonicalJson.str(insertion.text)
        ])
    ]);
  }

  private static namesValue(names: NameContext | null): CanonicalValue {
    if (names === null) {
      return CanonicalJson.nullValue();
    }
    const candidates: CanonicalValue[] = [];
    for (let i = 0; i < names.candidates.length; i++) {
      const candidate: NameCandidate = names.candidates[i];
      candidates.push(DiagnosticOccurrence.cobj([
        'name', CanonicalJson.str(candidate.name),
        'kind', CanonicalJson.str(candidate.kind),
        'type', CanonicalJson.str(candidate.type),
        'declarationRange', DiagnosticOccurrence.rangeOrNull(candidate.declarationRange),
        'distance', CanonicalJson.intValue(candidate.distance),
        'scopeDepth', CanonicalJson.intValue(candidate.scopeDepth)
      ]));
    }
    const observations: CanonicalValue[] = [];
    for (let i = 0; i < names.observations.length; i++) {
      const observation: NameObservation = names.observations[i];
      observations.push(DiagnosticOccurrence.cobj([
        'name', CanonicalJson.str(observation.name),
        'kind', CanonicalJson.str(observation.kind),
        'status', CanonicalJson.str(observation.status),
        'declarationRange', DiagnosticOccurrence.rangeOrNull(observation.declarationRange)
      ]));
    }
    return DiagnosticOccurrence.cobj([
      'candidates', CanonicalJson.arr(candidates),
      'matchingCount', CanonicalJson.intValue(names.matchingCount),
      'truncated', CanonicalJson.bool(names.truncated),
      'observations', CanonicalJson.arr(observations),
      'observationCount', CanonicalJson.intValue(names.observationCount)
    ]);
  }

  private static constructionValue(construction: ConstructionContext | null): CanonicalValue {
    if (construction === null) {
      return CanonicalJson.nullValue();
    }
    return DiagnosticOccurrence.cobj([
      'className', CanonicalJson.str(construction.className),
      'provider', CanonicalJson.str(construction.provider),
      'declarationRange', DiagnosticOccurrence.rangeOrNull(construction.declarationRange),
      'fieldName', CanonicalJson.str(construction.fieldName),
      'optional', construction.optional === null ? CanonicalJson.nullValue() : CanonicalJson.bool(construction.optional),
      'fieldRange', DiagnosticOccurrence.rangeOrNull(construction.fieldRange),
      'annotationRange', DiagnosticOccurrence.rangeOrNull(construction.annotationRange)
    ]);
  }

  private static exportsValue(exports: ExportContext | null): CanonicalValue {
    if (exports === null) {
      return CanonicalJson.nullValue();
    }
    return DiagnosticOccurrence.cobj([
      'alias', CanonicalJson.str(exports.alias),
      'requested', CanonicalJson.str(exports.requested),
      'available', DiagnosticOccurrence.stringsValue(exports.available),
      'availableCount', CanonicalJson.intValue(exports.availableCount),
      'truncated', CanonicalJson.bool(exports.truncated),
      'importRange', DiagnosticOccurrence.rangeOrNull(exports.importRange)
    ]);
  }

  private static resolutionValue(resolution: ResolutionContext | null): CanonicalValue {
    if (resolution === null) {
      return CanonicalJson.nullValue();
    }
    return DiagnosticOccurrence.cobj([
      'specifier', CanonicalJson.str(resolution.specifier),
      'mode', CanonicalJson.str(resolution.mode),
      'attempted', DiagnosticOccurrence.stringsValue(resolution.attempted),
      'attemptedCount', CanonicalJson.intValue(resolution.attemptedCount),
      'truncated', CanonicalJson.bool(resolution.truncated)
    ]);
  }

  private static cycleValue(cycle: CycleContext | null): CanonicalValue {
    if (cycle === null) {
      return CanonicalJson.nullValue();
    }
    const edges: CanonicalValue[] = [];
    for (let i = 0; i < cycle.edges.length; i++) {
      const edge: CycleEdge = cycle.edges[i];
      edges.push(DiagnosticOccurrence.cobj([
        'from', CanonicalJson.str(edge.from),
        'to', CanonicalJson.str(edge.to),
        'importRange', DiagnosticOccurrence.rangeOrNull(edge.importRange)
      ]));
    }
    return DiagnosticOccurrence.cobj([
      'edges', CanonicalJson.arr(edges),
      'edgeCount', CanonicalJson.intValue(cycle.edgeCount),
      'truncated', CanonicalJson.bool(cycle.truncated)
    ]);
  }

  private static toolValue(tool: ToolContext | null): CanonicalValue {
    if (tool === null) {
      return CanonicalJson.nullValue();
    }
    return DiagnosticOccurrence.cobj([
      'operation', CanonicalJson.str(tool.operation),
      'executable', CanonicalJson.str(tool.executable),
      'exitCode', tool.exitCode === null ? CanonicalJson.nullValue() : CanonicalJson.intValue(tool.exitCode),
      'outcome', CanonicalJson.str(tool.outcome),
      'deadlineSeconds', CanonicalJson.intValue(tool.deadlineSeconds),
      'stdout', DiagnosticOccurrence.toolOutputValue(tool.stdout),
      'stderr', DiagnosticOccurrence.toolOutputValue(tool.stderr)
    ]);
  }

  private static toolOutputValue(output: ToolOutput | null): CanonicalValue {
    if (output === null) {
      return CanonicalJson.nullValue();
    }
    return DiagnosticOccurrence.cobj([
      'text', CanonicalJson.str(output.text),
      'byteCount', CanonicalJson.intValue(output.byteCount),
      'retainedByteCount', CanonicalJson.intValue(output.retainedByteCount),
      'truncated', CanonicalJson.bool(output.truncated)
    ]);
  }

  private static loweringValue(lowering: LoweringContext | null): CanonicalValue {
    if (lowering === null) {
      return CanonicalJson.nullValue();
    }
    return DiagnosticOccurrence.cobj([
      'module', CanonicalJson.str(lowering.module),
      'capability', CanonicalJson.str(lowering.capability),
      'validatorRule', CanonicalJson.str(lowering.validatorRule),
      'semanticProfile', CanonicalJson.str(lowering.semanticProfile),
      'irVersion', CanonicalJson.str(lowering.irVersion),
      'origin', CanonicalJson.str(lowering.origin)
    ]);
  }

  private static causeValue(cause: CauseContext | null): CanonicalValue {
    if (cause === null) {
      return CanonicalJson.nullValue();
    }
    return DiagnosticOccurrence.cobj([
      'reason', CanonicalJson.str(cause.reason),
      'operation', CanonicalJson.str(cause.operation),
      'range', DiagnosticOccurrence.rangeValue(cause.range),
      'previous', CanonicalJson.str(cause.previous)
    ]);
  }

  private static differenceValue(difference: LanguageDifference | null): CanonicalValue {
    if (difference === null) {
      return CanonicalJson.nullValue();
    }
    return DiagnosticOccurrence.cobj([
      'reference', CanonicalJson.str(difference.reference),
      'kind', CanonicalJson.str(difference.kind),
      'feature', CanonicalJson.str(difference.feature)
    ]);
  }
}
