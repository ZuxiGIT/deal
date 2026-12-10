import { UiCheckedSource } from './checked-source';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { Parser } from '../parser/parser';
import { DealType, TypeErrorType } from '../types/types';

export class UiCheckedAnnotationResult {
  readonly type: DealType | null;
  readonly diagnostics: CompilerDiagnostic[];

  constructor(type: DealType | null, diagnostics: CompilerDiagnostic[]) {
    this.type = type;
    this.diagnostics = diagnostics.slice();
  }
}

// Check exactly one data annotation against parser-ready, explicitly selected
// sources. The context is an implementation unit (possibly only imports); a
// .d.deal unit can supply declarations but is not a fragment host here.
// This does not publish an executable artifact or change the supplied sources.
export function checkUiAnnotation(fragmentFile: string, text: string, module: string,
                                  sources: Map<string, string>,
                                  importTargets: Map<string, Map<string, string>>): UiCheckedAnnotationResult {
  const original = sources.get(module);
  if (original === undefined || !module.endsWith('.deal') || module.endsWith('.d.deal')) {
    throw new Error('Missing supplied implementation context for annotation: ' + module);
  }

  // Do not let a fragment repair an invalid source closure, or consume failed
  // provider exports. Use the same closed check for the probe below.
  const base = UiCheckedSource.check(sources, importTargets);
  if (base.context === null) return new UiCheckedAnnotationResult(null, base.diagnostics);

  // Verify a complete standalone annotation before putting its bytes into a
  // declaration. Neither trailing tokens nor recovery nodes enter the probe.
  const parsed = Parser.parseTypeAnnotation(text, fragmentFile);
  if (parsed.type === null) return new UiCheckedAnnotationResult(null, parsed.diagnostics);

  let probe: string = 'uiAnnotationFragment';
  while (original.includes(probe)) probe += '_';
  const augmented = new Map<string, string>(sources);
  // Use a parameter, not a result position: void and never are not data.
  // Keep the module ID and its import selections unchanged so every nominal
  // still resolves to its exact defining unit. Semantic diagnostics retain the
  // core checker's coordinates in the augmented unit; syntax uses fragmentFile.
  augmented.set(module, original + '\nexport function ' + probe + '(value:\n' + text + '\n): void {}\n');
  const checked = UiCheckedSource.check(augmented, importTargets);
  const context = checked.context;
  if (context === null) return new UiCheckedAnnotationResult(null, checked.diagnostics);

  const signature = context.handlerSignature(module, probe);
  if (signature === null || signature.paramTypes.length !== 1
      || signature.paramTypes[0] instanceof TypeErrorType) {
    throw new Error('Missing checked annotation probe result: ' + module);
  }
  return new UiCheckedAnnotationResult(signature.paramTypes[0], checked.diagnostics);
}
