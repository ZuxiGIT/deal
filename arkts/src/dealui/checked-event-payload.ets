import { checkUiAnnotation } from './checked-annotation';
import { UiDiagnostic } from './diagnostic';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { DealType, TypeArray, TypeBoolean, TypeNullable, TypeNumber, TypeString,
  TypeUndefined } from '../types/types';

export class UiCheckedEventPayload {
  readonly type: DealType | null;
  readonly kind: string;

  constructor(type: DealType | null, kind: string) {
    this.type = type;
    this.kind = kind;
  }
}

export class UiCheckedEventPayloadResult {
  readonly payload: UiCheckedEventPayload | null;
  readonly diagnostics: CompilerDiagnostic[];

  constructor(payload: UiCheckedEventPayload | null, diagnostics: CompilerDiagnostic[]) {
    this.payload = payload;
    this.diagnostics = diagnostics.slice();
  }
}

// The JVM event ingress rule concerns the payload annotation itself, including
// every array layer. It does not reject optional fields in a nominal schema.
function admitsUndefined(type: DealType): boolean {
  let current: DealType = type;
  while (true) {
    if (current instanceof TypeUndefined) return true;
    if (current instanceof TypeNullable) {
      if (current.admitsUndefined) return true;
      current = current.inner;
    } else if (current instanceof TypeArray) {
      current = current.element;
    } else {
      return false;
    }
  }
}

// The caller supplies the complete authored annotation and the parser-ready
// pack context with its exact import selections. No pack parsing, provider
// discovery, entry import synthesis, or decoding-schema validation is done here.
// A null annotation means a declared payload-less event; no type lookup is
// needed for that event. A null result payload instead means core check failure.
export function checkUiEventPayload(fragmentFile: string, annotation: string | null, module: string,
                                    sources: Map<string, string>,
                                    importTargets: Map<string, Map<string, string>>): UiCheckedEventPayloadResult {
  if (annotation === null) {
    return new UiCheckedEventPayloadResult(new UiCheckedEventPayload(null, 'none'), []);
  }
  const checked = checkUiAnnotation(fragmentFile, annotation, module, sources, importTargets);
  const type = checked.type;
  if (type === null) return new UiCheckedEventPayloadResult(null, checked.diagnostics);
  if (admitsUndefined(type)) {
    throw new UiDiagnostic('UI2053', 'JSON event ingress cannot represent undefined', fragmentFile, 1, 1);
  }
  let kind: string = 'json';
  if (type instanceof TypeNumber) kind = 'number';
  else if (type instanceof TypeBoolean) kind = 'boolean';
  else if (type instanceof TypeString) kind = 'string';
  return new UiCheckedEventPayloadResult(new UiCheckedEventPayload(type, kind), checked.diagnostics);
}
