// UiDiagnostic — port of deal.ui.UiDiagnostic: the Deal UI frontend's
// fail-closed diagnostic exception.

import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import {
  CallContext, CauseContext, ConstructionContext, CycleContext, CycleEdge,
  DiagnosticFacts, ExportContext, LanguageDifference, LoweringContext, NameCandidate,
  NameContext, NameObservation, Operand, OperatorContext, PathSegment, ResolutionContext,
  SyntaxContext, SyntaxInsertion, ToolContext, ToolOutput, TypeComponent, TypeMismatch
} from '../diagnostics/diagnostic-facts';
import { DiagnosticExcerpt } from '../diagnostics/diagnostic-excerpt';
import { MissingSymbol } from '../diagnostics/diagnostic-missing-symbol';
import { DiagnosticOccurrence } from '../diagnostics/diagnostic-occurrence';
import { DiagnosticNote, DiagnosticRange } from '../diagnostics/range';

// These carriers contain mutable arrays/maps even though their fields are
// readonly. Copy the typed evidence at the UI ownership boundary, not via
// wire JSON, which omits some producer fields (e.g. tool and ranking facts).
function copyRange(r: DiagnosticRange): DiagnosticRange {
  return new DiagnosticRange(r.file, r.startLine, r.startColumn, r.endLine, r.endColumn,
    r.startScalarOffset, r.endScalarOffset, r.scalarLength, r.origin);
}

function copyOptionalRange(r: DiagnosticRange | null): DiagnosticRange | null {
  return r === null ? null : copyRange(r);
}

function copyOutput(output: ToolOutput | null): ToolOutput | null {
  return output === null ? null : new ToolOutput(output.text, output.byteCount,
    output.retainedByteCount, output.truncated);
}

function copyFacts(f: DiagnosticFacts): DiagnosticFacts {
  const call = f.call;
  const operator = f.operator;
  const mismatch = f.mismatch;
  const syntax = f.syntax;
  const names = f.names;
  const construction = f.construction;
  const exports = f.exports;
  const resolution = f.resolution;
  const cycle = f.cycle;
  const tool = f.tool;
  const lowering = f.lowering;
  const cause = f.cause;
  const difference = f.languageDifference;
  const insertion = syntax === null ? null : syntax.insertion;
  return new DiagnosticFacts(f.reason, f.operation, f.expected, f.actual, f.guidance,
    f.path.map((p: PathSegment) => new PathSegment(p.kind, p.name)),
    call === null ? null : new CallContext(call.callee, call.signature,
      copyOptionalRange(call.declarationRange), call.argumentIndex, call.parameterName,
      call.expectedCount, call.actualCount, copyOptionalRange(call.parameterRange)),
    operator === null ? null : new OperatorContext(operator.token,
      operator.operands.map((o: Operand) => new Operand(o.role, o.type, copyRange(o.range))),
      operator.acceptedCombinations),
    mismatch === null ? null : new TypeMismatch(mismatch.rule,
      mismatch.path.map((p: TypeComponent) => new TypeComponent(p.kind, p.index)),
      mismatch.expected, mismatch.actual, mismatch.truncated),
    syntax === null ? null : new SyntaxContext(syntax.context, syntax.expectedKinds,
      syntax.foundKind, syntax.lexeme, syntax.lexemeLength, syntax.truncated,
      insertion === null ? null : new SyntaxInsertion(insertion.utf16Offset, insertion.text)),
    names === null ? null : new NameContext(
      names.candidates.map((c: NameCandidate) => new NameCandidate(c.name, c.kind, c.type,
        copyOptionalRange(c.declarationRange), c.distance, c.scopeDepth)), names.matchingCount,
      names.truncated, names.observations.map((o: NameObservation) => new NameObservation(o.name,
        o.kind, o.status, copyOptionalRange(o.declarationRange))), names.observationCount),
    construction === null ? null : new ConstructionContext(construction.className,
      construction.provider, copyOptionalRange(construction.declarationRange), construction.fieldName,
      construction.optional, copyOptionalRange(construction.fieldRange),
      copyOptionalRange(construction.annotationRange)),
    exports === null ? null : new ExportContext(exports.alias, exports.requested,
      exports.available, exports.availableCount, exports.truncated, copyOptionalRange(exports.importRange)),
    resolution === null ? null : new ResolutionContext(resolution.specifier, resolution.mode,
      resolution.attempted, resolution.attemptedCount, resolution.truncated),
    cycle === null ? null : new CycleContext(cycle.edges.map((e: CycleEdge) =>
      new CycleEdge(e.from, e.to, copyOptionalRange(e.importRange))), cycle.edgeCount, cycle.truncated),
    tool === null ? null : new ToolContext(tool.operation, tool.executable, tool.exitCode,
      tool.outcome, tool.deadlineSeconds, copyOutput(tool.stdout), copyOutput(tool.stderr)),
    lowering === null ? null : new LoweringContext(lowering.module, lowering.capability,
      lowering.validatorRule, lowering.semanticProfile, lowering.irVersion, lowering.origin),
    cause === null ? null : new CauseContext(cause.reason, cause.operation, copyRange(cause.range), cause.previous),
    difference === null ? null : new LanguageDifference(difference.reference, difference.kind, difference.feature));
}

function copyDiagnostic(d: CompilerDiagnostic): CompilerDiagnostic {
  const excerpt = d.excerpt;
  const occurrence = d.occurrence;
  return new CompilerDiagnostic(d.code, d.severity, d.message, copyRange(d.range),
    d.notes.map((n: DiagnosticNote) => new DiagnosticNote(n.message, copyOptionalRange(n.range))),
    d.missingSymbols.map((s: MissingSymbol) => new MissingSymbol(s.kind, s.name, s.namespace, s.constraints)),
    copyFacts(d.facts), excerpt === null ? null : new DiagnosticExcerpt(excerpt.text,
      excerpt.startScalarOffset, excerpt.endScalarOffset, excerpt.sourceLength,
      excerpt.omittedBefore, excerpt.omittedAfter, excerpt.primaryTruncated),
    occurrence === null ? null : new DiagnosticOccurrence(occurrence.sourceRevision,
      occurrence.occurrenceId, occurrence.rootCauseId, occurrence.snapshotKind, occurrence.sourceRevisions));
}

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
  private producerFacts: DiagnosticFacts | null = null;
  private readonly observed: Map<string, string> = new Map<string, string>();
  private batch: CompilerDiagnostic[] = [];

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

  facts(): DiagnosticFacts {
    const facts = this.producerFacts;
    return facts === null
      ? new DiagnosticFacts(this.code, 'ui.check', this.expected, this.actual, [])
      : copyFacts(facts);
  }

  withFacts(value: DiagnosticFacts): UiDiagnostic {
    this.producerFacts = copyFacts(value);
    return this;
  }

  // Capture consumed bytes; later observations must not replace the snapshot.
  withSources(sources: Map<string, string>): UiDiagnostic {
    sources.forEach((source: string, file: string) => {
      if (!this.observed.has(file)) this.observed.set(file, source);
    });
    return this;
  }

  sources(): Map<string, string> {
    return new Map<string, string>(this.observed);
  }

  compilerDiagnostics(): CompilerDiagnostic[] {
    return this.batch.map(copyDiagnostic);
  }

  // A compiler-owned batch must pass through UI without reconstructing its
  // diagnostics from the first error's display coordinates.
  static compilerBatch(diagnostics: CompilerDiagnostic[], file: string, source: string): UiDiagnostic {
    const first: CompilerDiagnostic | undefined = diagnostics.find((d: CompilerDiagnostic) => d.severity === 'error');
    if (first === undefined) throw new Error('Missing error in UI compiler diagnostic batch');
    const range = first.range;
    const result = new UiDiagnostic(first.code, first.message, range.file, range.startLine,
      range.startColumn, first.facts.expected, first.facts.actual, range.endLine,
      Math.max(1, range.endColumn - 1));
    result.batch = diagnostics.map(copyDiagnostic);
    return result.withSources(new Map<string, string>([[file, source]]));
  }
}
