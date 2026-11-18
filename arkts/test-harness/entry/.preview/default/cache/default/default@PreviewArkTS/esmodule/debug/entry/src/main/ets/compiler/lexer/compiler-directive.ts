import type { DiagnosticRange } from '../diagnostics/range';
export class DirectiveName {
    readonly text: string;
    private constructor(text: string) {
        this.text = text;
    }
    static readonly JSONABLE: DirectiveName = new DirectiveName('jsonable');
    isDeclarationDirective(): boolean {
        return true;
    }
    isFileDirective(): boolean {
        return false;
    }
}
export class CompilerDirective {
    readonly eventIndex: number;
    readonly name: DirectiveName | null;
    readonly rawArgument: string;
    readonly trimmedArgument: string;
    readonly sourceRange: DiagnosticRange;
    readonly nameRange: DiagnosticRange;
    readonly precedingNonCommentTokenCount: number;
    readonly declarationAnchorTokenIndex: number | null;
    constructor(eventIndex: number, name: DirectiveName | null, rawArgument: string, trimmedArgument: string, sourceRange: DiagnosticRange, nameRange: DiagnosticRange, precedingNonCommentTokenCount: number, declarationAnchorTokenIndex: number | null) {
        if (eventIndex < 0) {
            throw new Error('eventIndex must be >= 0, got ' + eventIndex);
        }
        if (rawArgument === null) {
            throw new Error('rawArgument must not be null');
        }
        if (trimmedArgument === null) {
            throw new Error('trimmedArgument must not be null');
        }
        if (sourceRange === null) {
            throw new Error('sourceRange must not be null');
        }
        if (nameRange === null) {
            throw new Error('nameRange must not be null');
        }
        if (precedingNonCommentTokenCount < 0) {
            throw new Error('precedingNonCommentTokenCount must be >= 0, got ' + precedingNonCommentTokenCount);
        }
        if (declarationAnchorTokenIndex !== null && declarationAnchorTokenIndex < 0) {
            throw new Error('declarationAnchorTokenIndex must be >= 0 or null, got ' + declarationAnchorTokenIndex);
        }
        this.eventIndex = eventIndex;
        this.name = name;
        this.rawArgument = rawArgument;
        this.trimmedArgument = trimmedArgument;
        this.sourceRange = sourceRange;
        this.nameRange = nameRange;
        this.precedingNonCommentTokenCount = precedingNonCommentTokenCount;
        this.declarationAnchorTokenIndex = declarationAnchorTokenIndex;
    }
    withDeclarationAnchor(tokenIndex: number): CompilerDirective {
        return new CompilerDirective(this.eventIndex, this.name, this.rawArgument, this.trimmedArgument, this.sourceRange, this.nameRange, this.precedingNonCommentTokenCount, tokenIndex);
    }
    isUnanchored(): boolean {
        return this.declarationAnchorTokenIndex === null;
    }
}
