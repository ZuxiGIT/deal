import { DiagnosticRange } from './range';

export class PathKind {
  static readonly FIELD: string = 'FIELD';
  static readonly ARRAY_ELEMENT: string = 'ARRAY_ELEMENT';
}

export class PathSegment {
  readonly kind: string;
  readonly name: string;

  constructor(kind: string, name: string) {
    if (kind === null) {
      throw new Error('kind');
    }
    if (name === null) {
      throw new Error('name');
    }
    if (kind === PathKind.ARRAY_ELEMENT && name.length !== 0) {
      throw new Error('Schema array elements have no concrete index');
    }
    this.kind = kind;
    this.name = name;
  }
}

export class CallContext {
  readonly callee: string;
  readonly signature: string;
  readonly declarationRange: DiagnosticRange | null;
  readonly argumentIndex: number;
  readonly parameterName: string;
  readonly expectedCount: number;
  readonly actualCount: number;
  readonly parameterRange: DiagnosticRange | null;

  constructor(callee: string, signature: string, declarationRange: DiagnosticRange | null,
              argumentIndex: number, parameterName: string, expectedCount: number,
              actualCount: number, parameterRange: DiagnosticRange | null) {
    if (callee === null) {
      throw new Error('callee');
    }
    if (signature === null) {
      throw new Error('signature');
    }
    if (parameterName === null) {
      throw new Error('parameterName');
    }
    if (argumentIndex < -1 || expectedCount < 0 || actualCount < 0 || argumentIndex >= actualCount) {
      throw new Error('Invalid call diagnostic geometry');
    }
    this.callee = callee;
    this.signature = signature;
    this.declarationRange = declarationRange;
    this.argumentIndex = argumentIndex;
    this.parameterName = parameterName;
    this.expectedCount = expectedCount;
    this.actualCount = actualCount;
    this.parameterRange = parameterRange;
  }
}

export class Operand {
  readonly role: string;
  readonly type: string;
  readonly range: DiagnosticRange;

  constructor(role: string, type: string, range: DiagnosticRange) {
    if (role === null) {
      throw new Error('role');
    }
    if (type === null) {
      throw new Error('type');
    }
    if (range === null) {
      throw new Error('range');
    }
    this.role = role;
    this.type = type;
    this.range = range;
  }
}

export class OperatorContext {
  readonly token: string;
  readonly operands: Operand[];
  readonly acceptedCombinations: string[];

  constructor(token: string, operands: Operand[], acceptedCombinations: string[]) {
    if (token === null) {
      throw new Error('token');
    }
    if (operands === null) {
      throw new Error('operands');
    }
    if (acceptedCombinations === null) {
      throw new Error('acceptedCombinations');
    }
    this.token = token;
    this.operands = operands.slice();
    this.acceptedCombinations = acceptedCombinations.slice();
  }
}

export class TypeComponentKind {
  static readonly ARRAY_ELEMENT: string = 'ARRAY_ELEMENT';
  static readonly NULLABLE_INNER: string = 'NULLABLE_INNER';
  static readonly FUNCTION_RESULT: string = 'FUNCTION_RESULT';
  static readonly FUNCTION_PARAMETER: string = 'FUNCTION_PARAMETER';
}

export class TypeComponent {
  readonly kind: string;
  readonly index: number;

  constructor(kind: string, index: number) {
    if (kind === null) {
      throw new Error('kind');
    }
    if (kind === TypeComponentKind.FUNCTION_PARAMETER ? index < 0 : index !== -1) {
      throw new Error('Invalid type component index');
    }
    this.kind = kind;
    this.index = index;
  }
}

export class TypeMismatch {
  readonly rule: string;
  readonly path: TypeComponent[];
  readonly expected: string;
  readonly actual: string;
  readonly truncated: boolean;

  constructor(rule: string, path: TypeComponent[], expected: string, actual: string,
              truncated: boolean) {
    if (rule === null) {
      throw new Error('rule');
    }
    if (path === null) {
      throw new Error('path');
    }
    if (expected === null) {
      throw new Error('expected');
    }
    if (actual === null) {
      throw new Error('actual');
    }
    this.rule = rule;
    this.path = path.slice();
    this.expected = expected;
    this.actual = actual;
    this.truncated = truncated;
  }
}

export class SyntaxInsertion {
  readonly utf16Offset: number;
  readonly text: string;

  constructor(utf16Offset: number, text: string) {
    if (utf16Offset < 0 || text !== ';') {
      throw new Error('Unsupported syntax insertion');
    }
    this.utf16Offset = utf16Offset;
    this.text = text;
  }
}

export class SyntaxContext {
  readonly context: string;
  readonly expectedKinds: string[];
  readonly foundKind: string;
  readonly lexeme: string;
  readonly lexemeLength: number;
  readonly truncated: boolean;
  readonly insertion: SyntaxInsertion | null;

  constructor(context: string, expectedKinds: string[], foundKind: string, lexeme: string,
              lexemeLength: number, truncated: boolean,
              insertion?: SyntaxInsertion | null) {
    if (context === null) {
      throw new Error('context');
    }
    if (expectedKinds === null) {
      throw new Error('expectedKinds');
    }
    if (foundKind === null) {
      throw new Error('foundKind');
    }
    if (lexeme === null) {
      throw new Error('lexeme');
    }
    if (lexemeLength < lexeme.length || truncated !== (lexemeLength > lexeme.length)) {
      throw new Error('Invalid syntax lexeme geometry');
    }
    this.context = context;
    this.expectedKinds = expectedKinds.slice();
    this.foundKind = foundKind;
    this.lexeme = lexeme;
    this.lexemeLength = lexemeLength;
    this.truncated = truncated;
    this.insertion = insertion === undefined ? null : insertion;
  }

  withInsertion(value: SyntaxInsertion | null): SyntaxContext {
    return new SyntaxContext(this.context, this.expectedKinds, this.foundKind, this.lexeme,
      this.lexemeLength, this.truncated, value);
  }
}

export class NameCandidate {
  readonly name: string;
  readonly kind: string;
  readonly type: string;
  readonly declarationRange: DiagnosticRange | null;
  readonly distance: number;
  readonly scopeDepth: number;

  constructor(name: string, kind: string, type: string,
              declarationRange: DiagnosticRange | null, distance: number,
              scopeDepth: number) {
    if (name === null) {
      throw new Error('name');
    }
    if (kind === null) {
      throw new Error('kind');
    }
    if (type === null) {
      throw new Error('type');
    }
    if (distance < 0 || scopeDepth < 0) {
      throw new Error('Invalid name candidate rank');
    }
    this.name = name;
    this.kind = kind;
    this.type = type;
    this.declarationRange = declarationRange;
    this.distance = distance;
    this.scopeDepth = scopeDepth;
  }
}

export class LookupStatus {
  static readonly NOT_FOUND_IN_LEXICAL_OR_IMPORTED_SURFACES: string = 'NOT_FOUND_IN_LEXICAL_OR_IMPORTED_SURFACES';
  static readonly DECLARED_LATER: string = 'DECLARED_LATER';
  static readonly OUT_OF_SCOPE: string = 'OUT_OF_SCOPE';
  static readonly IMPORTED_MEMBER: string = 'IMPORTED_MEMBER';
  static readonly WRONG_NAMESPACE: string = 'WRONG_NAMESPACE';
}

export class NameObservation {
  readonly name: string;
  readonly kind: string;
  readonly status: string;
  readonly declarationRange: DiagnosticRange | null;

  constructor(name: string, kind: string, status: string,
              declarationRange: DiagnosticRange | null) {
    if (name === null) {
      throw new Error('name');
    }
    if (kind === null) {
      throw new Error('kind');
    }
    if (status === null) {
      throw new Error('status');
    }
    this.name = name;
    this.kind = kind;
    this.status = status;
    this.declarationRange = declarationRange;
  }
}

export class NameContext {
  readonly candidates: NameCandidate[];
  readonly matchingCount: number;
  readonly truncated: boolean;
  readonly observations: NameObservation[];
  readonly observationCount: number;

  constructor(candidates: NameCandidate[], matchingCount: number, truncated: boolean,
              observations?: NameObservation[], observationCount?: number) {
    if (candidates === null) {
      throw new Error('candidates');
    }
    const retainedObservations: NameObservation[] = observations === undefined ? [] : observations.slice();
    const retainedObservationCount: number = observationCount === undefined ? 0 : observationCount;
    if (retainedObservationCount < retainedObservations.length) {
      throw new Error('Invalid lookup observation count');
    }
    if (matchingCount < candidates.length || truncated !== (matchingCount > candidates.length)) {
      throw new Error('Invalid name candidate count');
    }
    this.candidates = candidates.slice();
    this.matchingCount = matchingCount;
    this.truncated = truncated;
    this.observations = retainedObservations;
    this.observationCount = retainedObservationCount;
  }
}

export class ConstructionContext {
  readonly className: string;
  readonly provider: string;
  readonly declarationRange: DiagnosticRange | null;
  readonly fieldName: string;
  readonly optional: boolean | null;
  readonly fieldRange: DiagnosticRange | null;
  readonly annotationRange: DiagnosticRange | null;

  constructor(className: string, provider: string, declarationRange: DiagnosticRange | null,
              fieldName: string, optional: boolean | null, fieldRange: DiagnosticRange | null,
              annotationRange: DiagnosticRange | null) {
    if (className === null) {
      throw new Error('className');
    }
    if (provider === null) {
      throw new Error('provider');
    }
    if (fieldName === null) {
      throw new Error('fieldName');
    }
    this.className = className;
    this.provider = provider;
    this.declarationRange = declarationRange;
    this.fieldName = fieldName;
    this.optional = optional;
    this.fieldRange = fieldRange;
    this.annotationRange = annotationRange;
  }
}

export class ExportContext {
  readonly alias: string;
  readonly requested: string;
  readonly available: string[];
  readonly availableCount: number;
  readonly truncated: boolean;
  readonly importRange: DiagnosticRange | null;

  constructor(alias: string, requested: string, available: string[], availableCount: number,
              truncated: boolean, importRange: DiagnosticRange | null) {
    if (alias === null) {
      throw new Error('alias');
    }
    if (requested === null) {
      throw new Error('requested');
    }
    if (available === null) {
      throw new Error('available');
    }
    if (availableCount < available.length || truncated !== (availableCount > available.length)) {
      throw new Error('Invalid export count');
    }
    this.alias = alias;
    this.requested = requested;
    this.available = available.slice();
    this.availableCount = availableCount;
    this.truncated = truncated;
    this.importRange = importRange;
  }
}

export class ResolutionContext {
  readonly specifier: string;
  readonly mode: string;
  readonly attempted: string[];
  readonly attemptedCount: number;
  readonly truncated: boolean;

  constructor(specifier: string, mode: string, attempted: string[], attemptedCount: number,
              truncated: boolean) {
    if (specifier === null) {
      throw new Error('specifier');
    }
    if (mode === null) {
      throw new Error('mode');
    }
    if (attempted === null) {
      throw new Error('attempted');
    }
    if (attemptedCount < attempted.length || truncated !== (attemptedCount > attempted.length)) {
      throw new Error('Invalid resolution attempt count');
    }
    this.specifier = specifier;
    this.mode = mode;
    this.attempted = attempted.slice();
    this.attemptedCount = attemptedCount;
    this.truncated = truncated;
  }
}

export class CycleEdge {
  readonly from: string;
  readonly to: string;
  readonly importRange: DiagnosticRange | null;

  constructor(from: string, to: string, importRange: DiagnosticRange | null) {
    if (from === null) {
      throw new Error('from');
    }
    if (to === null) {
      throw new Error('to');
    }
    this.from = from;
    this.to = to;
    this.importRange = importRange;
  }
}

export class CycleContext {
  readonly edges: CycleEdge[];
  readonly edgeCount: number;
  readonly truncated: boolean;

  constructor(edges: CycleEdge[], edgeCount: number, truncated: boolean) {
    if (edges === null) {
      throw new Error('edges');
    }
    if (edgeCount < edges.length || truncated !== (edgeCount > edges.length)) {
      throw new Error('Invalid cycle edge count');
    }
    for (let i = 1; i < edges.length; i++) {
      if (edges[i - 1].to !== edges[i].from) {
        throw new Error('Disconnected cycle witness');
      }
    }
    if (!truncated && edges.length !== 0
        && edges[edges.length - 1].to !== edges[0].from) {
      throw new Error('Unclosed cycle witness');
    }
    this.edges = edges.slice();
    this.edgeCount = edgeCount;
    this.truncated = truncated;
  }
}

export class ToolOutcome {
  static readonly EXITED: string = 'EXITED';
  static readonly START_FAILED: string = 'START_FAILED';
  static readonly INTERRUPTED: string = 'INTERRUPTED';
  static readonly TIMED_OUT: string = 'TIMED_OUT';
}

export class ToolOutput {
  readonly text: string;
  readonly byteCount: number;
  readonly retainedByteCount: number;
  readonly truncated: boolean;

  constructor(text: string, byteCount: number, retainedByteCount: number, truncated: boolean) {
    if (text === null) {
      throw new Error('text');
    }
    if (retainedByteCount < 0 || byteCount < retainedByteCount
        || truncated !== (byteCount > retainedByteCount)) {
      throw new Error('Invalid tool output count');
    }
    this.text = text;
    this.byteCount = byteCount;
    this.retainedByteCount = retainedByteCount;
    this.truncated = truncated;
  }
}

export class ToolContext {
  readonly operation: string;
  readonly executable: string;
  readonly exitCode: number | null;
  readonly outcome: string;
  readonly deadlineSeconds: number;
  readonly stdout: ToolOutput | null;
  readonly stderr: ToolOutput | null;

  constructor(operation: string, executable: string, exitCode: number | null,
              outcome: string, deadlineSeconds: number, stdout: ToolOutput | null,
              stderr: ToolOutput | null) {
    if (operation === null) {
      throw new Error('operation');
    }
    if (executable === null) {
      throw new Error('executable');
    }
    if (outcome === null) {
      throw new Error('outcome');
    }
    if (deadlineSeconds < 0 || (outcome === ToolOutcome.EXITED) !== (exitCode !== null)) {
      throw new Error('Invalid tool outcome');
    }
    this.operation = operation;
    this.executable = executable;
    this.exitCode = exitCode;
    this.outcome = outcome;
    this.deadlineSeconds = deadlineSeconds;
    this.stdout = stdout;
    this.stderr = stderr;
  }
}

export class LoweringContext {
  readonly module: string;
  readonly capability: string;
  readonly validatorRule: string;
  readonly semanticProfile: string;
  readonly irVersion: string;
  readonly origin: string;

  constructor(module: string, capability: string, validatorRule: string,
              semanticProfile: string, irVersion: string, origin: string) {
    if (module === null) {
      throw new Error('module');
    }
    if (capability === null) {
      throw new Error('capability');
    }
    if (validatorRule === null) {
      throw new Error('validatorRule');
    }
    if (semanticProfile === null) {
      throw new Error('semanticProfile');
    }
    if (irVersion === null) {
      throw new Error('irVersion');
    }
    if (origin === null) {
      throw new Error('origin');
    }
    this.module = module;
    this.capability = capability;
    this.validatorRule = validatorRule;
    this.semanticProfile = semanticProfile;
    this.irVersion = irVersion;
    this.origin = origin;
  }
}

export class CauseContext {
  readonly reason: string;
  readonly operation: string;
  readonly range: DiagnosticRange;
  readonly previous: string;

  constructor(reason: string, operation: string, range: DiagnosticRange, previous: string) {
    if (reason === null) {
      throw new Error('reason');
    }
    if (operation === null) {
      throw new Error('operation');
    }
    if (range === null) {
      throw new Error('range');
    }
    if (previous === null) {
      throw new Error('previous');
    }
    this.reason = reason;
    this.operation = operation;
    this.range = range;
    this.previous = previous;
  }
}

export class LanguageDifference {
  readonly reference: string;
  readonly kind: string;
  readonly feature: string;

  constructor(reference: string, kind: string, feature: string) {
    if (reference === null) {
      throw new Error('reference');
    }
    if (kind === null) {
      throw new Error('kind');
    }
    if (feature === null) {
      throw new Error('feature');
    }
    this.reference = reference;
    this.kind = kind;
    this.feature = feature;
  }
}

export class DiagnosticFacts {
  readonly reason: string;
  readonly operation: string;
  readonly expected: string;
  readonly actual: string;
  readonly guidance: string[];
  readonly path: PathSegment[];
  readonly call: CallContext | null;
  readonly operator: OperatorContext | null;
  readonly mismatch: TypeMismatch | null;
  readonly syntax: SyntaxContext | null;
  readonly names: NameContext | null;
  readonly construction: ConstructionContext | null;
  readonly exports: ExportContext | null;
  readonly resolution: ResolutionContext | null;
  readonly cycle: CycleContext | null;
  readonly tool: ToolContext | null;
  readonly lowering: LoweringContext | null;
  readonly cause: CauseContext | null;
  readonly languageDifference: LanguageDifference | null;

  constructor(reason: string, operation: string, expected: string, actual: string,
              guidance: string[], path?: PathSegment[], call?: CallContext | null,
              operator?: OperatorContext | null, mismatch?: TypeMismatch | null,
              syntax?: SyntaxContext | null, names?: NameContext | null,
              construction?: ConstructionContext | null, exports?: ExportContext | null,
              resolution?: ResolutionContext | null, cycle?: CycleContext | null,
              tool?: ToolContext | null, lowering?: LoweringContext | null,
              cause?: CauseContext | null, languageDifference?: LanguageDifference | null) {
    if (reason === null) {
      throw new Error('reason');
    }
    if (operation === null) {
      throw new Error('operation');
    }
    if (expected === null) {
      throw new Error('expected');
    }
    if (actual === null) {
      throw new Error('actual');
    }
    if (guidance === null) {
      throw new Error('guidance');
    }
    this.reason = reason;
    this.operation = operation;
    this.expected = expected;
    this.actual = actual;
    this.guidance = guidance.slice();
    this.path = path === undefined ? [] : path.slice();
    this.call = call === undefined ? null : call;
    this.operator = operator === undefined ? null : operator;
    this.mismatch = mismatch === undefined ? null : mismatch;
    this.syntax = syntax === undefined ? null : syntax;
    this.names = names === undefined ? null : names;
    this.construction = construction === undefined ? null : construction;
    this.exports = exports === undefined ? null : exports;
    this.resolution = resolution === undefined ? null : resolution;
    this.cycle = cycle === undefined ? null : cycle;
    this.tool = tool === undefined ? null : tool;
    this.lowering = lowering === undefined ? null : lowering;
    this.cause = cause === undefined ? null : cause;
    this.languageDifference = languageDifference === undefined ? null : languageDifference;
  }

  withGuidance(value: string[]): DiagnosticFacts {
    return new DiagnosticFacts(this.reason, this.operation, this.expected, this.actual, value,
      this.path, this.call, this.operator, this.mismatch, this.syntax, this.names,
      this.construction, this.exports, this.resolution, this.cycle, this.tool,
      this.lowering, this.cause, this.languageDifference);
  }

  withCall(value: CallContext | null): DiagnosticFacts {
    return new DiagnosticFacts(this.reason, this.operation, this.expected, this.actual, this.guidance,
      this.path, value, this.operator, this.mismatch, this.syntax, this.names,
      this.construction, this.exports, this.resolution, this.cycle, this.tool,
      this.lowering, this.cause, this.languageDifference);
  }

  withOperator(value: OperatorContext | null): DiagnosticFacts {
    return new DiagnosticFacts(this.reason, this.operation, this.expected, this.actual, this.guidance,
      this.path, this.call, value, this.mismatch, this.syntax, this.names,
      this.construction, this.exports, this.resolution, this.cycle, this.tool,
      this.lowering, this.cause, this.languageDifference);
  }

  withMismatch(value: TypeMismatch | null): DiagnosticFacts {
    return new DiagnosticFacts(this.reason, this.operation, this.expected, this.actual, this.guidance,
      this.path, this.call, this.operator, value, this.syntax, this.names,
      this.construction, this.exports, this.resolution, this.cycle, this.tool,
      this.lowering, this.cause, this.languageDifference);
  }

  withSyntax(value: SyntaxContext | null): DiagnosticFacts {
    return new DiagnosticFacts(this.reason, this.operation, this.expected, this.actual, this.guidance,
      this.path, this.call, this.operator, this.mismatch, value, this.names,
      this.construction, this.exports, this.resolution, this.cycle, this.tool,
      this.lowering, this.cause, this.languageDifference);
  }

  withNames(value: NameContext | null): DiagnosticFacts {
    return new DiagnosticFacts(this.reason, this.operation, this.expected, this.actual, this.guidance,
      this.path, this.call, this.operator, this.mismatch, this.syntax, value,
      this.construction, this.exports, this.resolution, this.cycle, this.tool,
      this.lowering, this.cause, this.languageDifference);
  }

  withConstruction(value: ConstructionContext | null): DiagnosticFacts {
    return new DiagnosticFacts(this.reason, this.operation, this.expected, this.actual, this.guidance,
      this.path, this.call, this.operator, this.mismatch, this.syntax, this.names,
      value, this.exports, this.resolution, this.cycle, this.tool,
      this.lowering, this.cause, this.languageDifference);
  }

  withExports(value: ExportContext | null): DiagnosticFacts {
    return new DiagnosticFacts(this.reason, this.operation, this.expected, this.actual, this.guidance,
      this.path, this.call, this.operator, this.mismatch, this.syntax, this.names,
      this.construction, value, this.resolution, this.cycle, this.tool,
      this.lowering, this.cause, this.languageDifference);
  }

  withResolution(value: ResolutionContext | null): DiagnosticFacts {
    return new DiagnosticFacts(this.reason, this.operation, this.expected, this.actual, this.guidance,
      this.path, this.call, this.operator, this.mismatch, this.syntax, this.names,
      this.construction, this.exports, value, this.cycle, this.tool,
      this.lowering, this.cause, this.languageDifference);
  }

  withCycle(value: CycleContext | null): DiagnosticFacts {
    return new DiagnosticFacts(this.reason, this.operation, this.expected, this.actual, this.guidance,
      this.path, this.call, this.operator, this.mismatch, this.syntax, this.names,
      this.construction, this.exports, this.resolution, value, this.tool,
      this.lowering, this.cause, this.languageDifference);
  }

  withTool(value: ToolContext | null): DiagnosticFacts {
    return new DiagnosticFacts(this.reason, this.operation, this.expected, this.actual, this.guidance,
      this.path, this.call, this.operator, this.mismatch, this.syntax, this.names,
      this.construction, this.exports, this.resolution, this.cycle, value,
      this.lowering, this.cause, this.languageDifference);
  }

  withLowering(value: LoweringContext | null): DiagnosticFacts {
    return new DiagnosticFacts(this.reason, this.operation, this.expected, this.actual, this.guidance,
      this.path, this.call, this.operator, this.mismatch, this.syntax, this.names,
      this.construction, this.exports, this.resolution, this.cycle, this.tool,
      value, this.cause, this.languageDifference);
  }

  withCause(value: CauseContext | null): DiagnosticFacts {
    return new DiagnosticFacts(this.reason, this.operation, this.expected, this.actual, this.guidance,
      this.path, this.call, this.operator, this.mismatch, this.syntax, this.names,
      this.construction, this.exports, this.resolution, this.cycle, this.tool,
      this.lowering, value, this.languageDifference);
  }

  withLanguageDifference(value: LanguageDifference | null): DiagnosticFacts {
    return new DiagnosticFacts(this.reason, this.operation, this.expected, this.actual, this.guidance,
      this.path, this.call, this.operator, this.mismatch, this.syntax, this.names,
      this.construction, this.exports, this.resolution, this.cycle, this.tool,
      this.lowering, this.cause, value);
  }

  static readonly EMPTY: DiagnosticFacts = new DiagnosticFacts('', '', '', '', []);
}
