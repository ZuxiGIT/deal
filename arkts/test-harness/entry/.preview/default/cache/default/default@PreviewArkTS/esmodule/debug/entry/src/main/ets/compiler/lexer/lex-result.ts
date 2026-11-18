import type { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import type { CompilerDirective } from './compiler-directive';
import type { Token } from './token';
export class LexResult {
    readonly tokens: Token[];
    readonly diagnostics: CompilerDiagnostic[];
    readonly directiveEvents: CompilerDirective[];
    constructor(tokens: Token[], diagnostics: CompilerDiagnostic[], directiveEvents: CompilerDirective[]) {
        if (tokens === null) {
            throw new Error('tokens must not be null');
        }
        if (diagnostics === null) {
            throw new Error('diagnostics must not be null');
        }
        if (directiveEvents === null) {
            throw new Error('directiveEvents must not be null');
        }
        this.tokens = tokens;
        this.diagnostics = diagnostics;
        this.directiveEvents = directiveEvents;
    }
    hasErrors(): boolean {
        for (let i = 0; i < this.diagnostics.length; i++) {
            if (this.diagnostics[i].severity === 'error') {
                return true;
            }
        }
        return false;
    }
}
