import { ArrayTypeNode, NamedType, NullableType, TypeNode } from '../ast/nodes';
import { NameResolver } from '../checker/name-resolver';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { Parser } from '../parser/parser';
import { spellType } from '../parser/type-spelling';

// Syntax facts only; not interchangeable with the production UI TypeRef.
// Arrays run from the leaf outward. Optional means null admission, not absence.
export class UiAnnotationType {
  readonly name: string;
  readonly optional: boolean;
  readonly undefined: boolean;
  readonly dimensions: number;
  private readonly readonlyFlags: boolean[];
  private readonly nullFlags: boolean[];
  private readonly undefinedFlags: boolean[];

  constructor(name: string, optional: boolean, undefinedMember: boolean, readonlyLayers: boolean[],
              nullableElements: boolean[], undefinedElements: boolean[]) {
    this.name = name;
    this.optional = optional;
    this.undefined = undefinedMember;
    this.dimensions = readonlyLayers.length;
    this.readonlyFlags = readonlyLayers.slice();
    this.nullFlags = nullableElements.slice();
    this.undefinedFlags = undefinedElements.slice();
  }

  get readonlyLayers(): boolean[] { return this.readonlyFlags.slice(); }
  get nullableElements(): boolean[] { return this.nullFlags.slice(); }
  get undefinedElements(): boolean[] { return this.undefinedFlags.slice(); }
}

export class UiAnnotationSyntaxResult {
  readonly type: UiAnnotationType | null;
  readonly diagnostics: CompilerDiagnostic[];

  constructor(type: UiAnnotationType | null, diagnostics: CompilerDiagnostic[]) {
    this.type = type;
    this.diagnostics = diagnostics.slice();
  }
}

// Input is one complete annotation, not a view/pack token stream. Diagnostics
// retain core coordinates in that input, not UI1007's first-token geometry.
export function parseUiAnnotation(source: string, file: string): UiAnnotationSyntaxResult {
  const parsed = Parser.parseTypeAnnotation(source, file);
  const type = parsed.type;
  if (type === null) return new UiAnnotationSyntaxResult(null, parsed.diagnostics);
  const diagnostics = parsed.diagnostics.concat(NameResolver.validateTypeShape(type));
  for (const diagnostic of diagnostics) {
    if (diagnostic.severity === 'error') return new UiAnnotationSyntaxResult(null, diagnostics);
  }
  return new UiAnnotationSyntaxResult(projectUiAnnotation(type), diagnostics);
}

// Project an already validated annotation without reparsing its spelling.
export function projectUiAnnotation(type: TypeNode, qualifier: ((name: string) => string) | null = null): UiAnnotationType {
  const readonlyLayers: boolean[] = [];
  const nulls: boolean[] = [];
  const missing: boolean[] = [];
  let outerNull: boolean = false;
  let outerUndefined: boolean = false;
  let nullable: boolean = false;
  let undefinedMember: boolean = false;
  let current = type;
  while (true) {
    if (current instanceof NullableType) {
      if (current.undefinedMember) undefinedMember = true;
      else nullable = true;
      current = current.innerType;
    } else if (current instanceof ArrayTypeNode) {
      if (readonlyLayers.length === 0) {
        outerNull = nullable;
        outerUndefined = undefinedMember;
      } else {
        nulls.push(nullable);
        missing.push(undefinedMember);
      }
      readonlyLayers.push(current.readonly);
      nullable = false;
      undefinedMember = false;
      current = current.elementType;
    } else {
      break;
    }
  }
  // Only authored unknown absorbs nullish members on the leaf. The erased
  // resolver tree is not a projection input and function signatures retain
  // their authored inner structure (including unknown inside a signature).
  if (current instanceof NamedType && current.name === 'unknown') {
    nullable = false;
    undefinedMember = false;
  }
  if (readonlyLayers.length === 0) {
    outerNull = nullable;
    outerUndefined = undefinedMember;
  } else {
    nulls.push(nullable);
    missing.push(undefinedMember);
  }
  return new UiAnnotationType(spellType(current, qualifier), outerNull, outerUndefined,
    readonlyLayers.reverse(), nulls.reverse(), missing.reverse());
}
