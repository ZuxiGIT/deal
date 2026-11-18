// Shared CLI contract types for the ArkTS compiler entry.
//
// Mirrors the reference JVM compiler's deal.Main compile options for the
// js backend; the parity gate invokes both sides with this identical shape.
export interface CompileOptions {
    entryPath: string;
    outputDir: string;
    backendName: string;
    diagnosticsJsonPath: string;
    verbose: boolean;
}
export function emptyCompileOptions(): CompileOptions {
    return {
        entryPath: '',
        outputDir: '',
        backendName: '',
        diagnosticsJsonPath: '',
        verbose: false
    };
}
