import { DiagnosticFacts, SyntaxContext, SyntaxInsertion } from './diagnostic-facts';
import { DiagnosticOccurrence } from './diagnostic-occurrence';
import { DiagnosticRange, RangeOrigin } from './range';

export class DiagnosticEditOffer {
  readonly sourceRevision: string;
  readonly file: string;
  readonly startUtf16Offset: number;
  readonly endUtf16Offset: number;
  readonly expectedText: string;
  readonly replacement: string;

  constructor(sourceRevision: string, file: string, startUtf16Offset: number,
              endUtf16Offset: number, expectedText: string, replacement: string) {
    if (sourceRevision === null) {
      throw new Error('sourceRevision');
    }
    if (file === null) {
      throw new Error('file');
    }
    if (expectedText === null) {
      throw new Error('expectedText');
    }
    if (replacement === null) {
      throw new Error('replacement');
    }
    if (startUtf16Offset < 0 || endUtf16Offset < startUtf16Offset
        || expectedText.length !== endUtf16Offset - startUtf16Offset) {
      throw new Error('Invalid exact edit geometry');
    }
    this.sourceRevision = sourceRevision;
    this.file = file;
    this.startUtf16Offset = startUtf16Offset;
    this.endUtf16Offset = endUtf16Offset;
    this.expectedText = expectedText;
    this.replacement = replacement;
  }

  static forDiagnostic(facts: DiagnosticFacts, occurrence: DiagnosticOccurrence | null,
                       range: DiagnosticRange | null): DiagnosticEditOffer | null {
    const syntax: SyntaxContext | null = facts.syntax;
    if (occurrence === null || syntax === null || syntax.insertion === null
        || range === null || range.origin !== RangeOrigin.SOURCE) {
      return null;
    }
    const insertion: SyntaxInsertion = syntax.insertion;
    if (insertion.utf16Offset !== range.startScalarOffset) {
      return null;
    }
    return new DiagnosticEditOffer(occurrence.sourceRevision, range.file,
      insertion.utf16Offset, insertion.utf16Offset, '', insertion.text);
  }

  applyChosen(actualFile: string, source: string): string {
    if (this.file !== actualFile
        || this.sourceRevision !== DiagnosticOccurrence.sourceRevision(actualFile, source)) {
      throw new Error('Stale syntax edit; inspect the current source revision');
    }
    if (this.endUtf16Offset > source.length
        || source.substring(this.startUtf16Offset, this.endUtf16Offset) !== this.expectedText) {
      throw new Error('Syntax edit text precondition failed');
    }
    return source.substring(0, this.startUtf16Offset) + this.replacement
      + source.substring(this.endUtf16Offset);
  }
}
