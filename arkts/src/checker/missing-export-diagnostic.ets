import { Span } from '../ast/nodes';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { DiagnosticCode } from '../diagnostics/diagnostic-code';
import { DiagnosticFacts, ExportContext } from '../diagnostics/diagnostic-facts';
import { ModuleSymbol } from './symbols';

// One producer for value and annotation lookup failures on an observed module surface.
export function missingExportDiagnostic(module: ModuleSymbol, requested: string,
                                        operation: string, use: Span): CompilerDiagnostic {
  const alias = module.name();
  const available: string[] = [];
  module.exports.forEach((value, key) => {
    available.push(key);
  });
  const listed = available.slice().sort().slice(0, 32);
  const importRange = module.importSpan.range();
  const facts = new DiagnosticFacts('module.export-missing', operation,
    'exported member of ' + alias, requested, [
      'Inspect the imported module and choose the intended existing export or revise its declaration; '
        + 'listed names do not establish type, call or construction compatibility.'
    ]).withExports(new ExportContext(alias, requested, listed, available.length,
      available.length > listed.length, importRange));
  return CompilerDiagnostic.error(DiagnosticCode.E2004,
    "Export '" + requested + "' not found in module '" + alias + "'. Available: " + available.join(', '),
    use.range()).withFacts(facts).withNote('Module imported here', importRange);
}
