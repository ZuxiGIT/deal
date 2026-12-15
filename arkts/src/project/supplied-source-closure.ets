// Internal, request-local checked facts over ModuleRegistry.forSuppliedSource.
// Callers supply exact parser-ready source and explicit import targets. This
// clean-only exit is not the JVM recovery snapshot: producer diagnostics are
// returned unmodified, and checking stops at the first failing checked module.
// AST and checker identities are borrowed for read-only compiler use, not
// published as an immutable snapshot. The closure owns its import inventory.

import { CallExpr, ClassField, ExpressionNode, IdentifierExpr, ImportDeclaration, MemberAccessExpr, ProgramNode,
  Property, QualifiedType, Span, TryStatement, TypeNode } from '../ast/nodes';
import { CheckResult } from '../checker/check-result';
import { DeclarationNode, SelectedTarget } from '../checker/checked-selections';
import { IntrinsicOperation } from '../checker/intrinsic-operation';
import { ModuleSymbol, Symbol } from '../checker/symbols';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { ParseResult } from '../parser/parser';
import { DealType } from '../types/types';
import { ModuleDependencyOrder } from './dependency-order';
import { EffectSyntaxStamp } from './effect-syntax-stamp';
import { ModuleRegistry, ProjectModuleInput } from './registry';
import { parseSuppliedSource } from './supplied-source-preparation';

export class SuppliedSourceModule {
  readonly path: string;
  readonly source: string;
  readonly program: ProgramNode;
  readonly checked: CheckResult;
  private readonly importTargets: Map<string, string>;
  private readonly expressionEnvelopes: Map<ExpressionNode, Span>;

  constructor(path: string, source: string, imports: Map<string, string>,
              parsed: ParseResult, checked: CheckResult) {
    this.path = path;
    this.source = source;
    this.importTargets = new Map<string, string>(imports);
    this.program = parsed.program;
    this.expressionEnvelopes = parsed.expressionEnvelopes();
    this.checked = checked;
  }

  // Publication returns a copy; callers cannot redirect a checked edge.
  get imports(): Map<string, string> {
    return new Map<string, string>(this.importTargets);
  }

  importTarget(raw: string): string | null {
    const target = this.importTargets.get(raw);
    return target === undefined ? null : target;
  }

  // For an expression from this program: keep authored parentheses separate
  // from the original node span used by binding occurrences.
  expressionEnvelope(node: ExpressionNode): Span {
    const envelope = this.expressionEnvelopes.get(node);
    return envelope === undefined ? node.span : envelope;
  }
}

export class SuppliedSourceOccurrence {
  readonly module: string;
  readonly kind: string;
  readonly node: Object;
  readonly span: Span;
  readonly target: Object | null;

  constructor(module: string, kind: string, node: Object, span: Span,
              target: Object | null) {
    this.module = module;
    this.kind = kind;
    this.node = node;
    this.span = span;
    this.target = target;
  }
}

function declarationSpan(node: DeclarationNode): Span {
  if (node instanceof TryStatement) {
    return (node as TryStatement).catchVarSpan;
  }
  return node.span;
}

export class SuppliedSourceClosure {
  private readonly modules: Map<string, SuppliedSourceModule> = new Map<string, SuppliedSourceModule>();
  private readonly paths: string[] = [];
  private readonly occurrencesByModule: Map<string, SuppliedSourceOccurrence[]> =
    new Map<string, SuppliedSourceOccurrence[]>();
  private readonly occurrencesByTarget: Map<Object, SuppliedSourceOccurrence[]> =
    new Map<Object, SuppliedSourceOccurrence[]>();
  private readonly effectSyntax = new Map<string, EffectSyntaxStamp>();

  private constructor(units: SuppliedSourceModule[]) {
    for (let i = 0; i < units.length; i++) {
      const unit = units[i];
      this.modules.set(unit.path, unit);
      this.paths.push(unit.path);
      this.effectSyntax.set(unit.path, new EffectSyntaxStamp(unit.program));
      this.indexOccurrences(unit);
    }
  }

  static check(sources: Map<string, string>,
               importTargets: Map<string, Map<string, string>>): SuppliedSourceClosureResult {
    if (!(sources instanceof Map) || !(importTargets instanceof Map)) {
      throw new Error('Supplied source closure requires explicit source and import maps');
    }
    const paths: string[] = Array.from(sources.keys());
    if (paths.length === 0) {
      throw new Error('No supplied source units');
    }
    if (paths.some((file: string): boolean => typeof file !== 'string')) {
      throw new Error('Invalid supplied source path');
    }
    importTargets.forEach((selected: Map<string, string>, file: string) => {
      if (typeof file !== 'string') {
        throw new Error('Invalid supplied import inventory path');
      }
      if (!sources.has(file)) {
        throw new Error('Unknown supplied import inventory: ' + file);
      }
    });

    paths.sort();
    // Validate the shape of the caller's inventory without consulting any AST.
    const inputs: ProjectModuleInput[] = [];
    const targets = new Map<string, Map<string, string>>();
    for (const file of paths) {
      const source = sources.get(file);
      const selected = importTargets.get(file);
      if (!file.endsWith('.deal') || typeof source !== 'string') {
        throw new Error('Invalid supplied source: ' + file);
      }
      if (!(selected instanceof Map)) {
        throw new Error('Missing supplied import inventory: ' + file);
      }
      selected.forEach((target: string, raw: string) => {
        if (typeof raw !== 'string') {
          throw new Error('Invalid supplied import selection: ' + file);
        }
        if (typeof target !== 'string' || target.length === 0) {
          throw new Error('Invalid supplied import target: ' + file + ' -> ' + raw);
        }
      });
      inputs.push(new ProjectModuleInput(file, source, file));
      targets.set(file, selected);
    }

    const parsedUnits: ParseResult[] = [];
    const diagnostics: CompilerDiagnostic[] = [];
    for (const input of inputs) {
      parsedUnits.push(parseSuppliedSource(input.source, input.sourceFile, diagnostics));
    }
    if (diagnostics.length > 0) {
      return new SuppliedSourceClosureResult(null, diagnostics);
    }

    // An import lost to parser recovery is not evidence of an unused selection.
    const programs = new Map<string, ProgramNode>();
    const edges = new Map<string, string[]>();
    const edgeSpans = new Map<string, Map<string, Span>>();
    const programSpans = new Map<string, Span>();
    for (let i = 0; i < inputs.length; i++) {
      const file = inputs[i].path;
      const program = parsedUnits[i].program;
      const selected = targets.get(file) as Map<string, string>;
      const declaredImports = new Set<string>();
      const spans = new Map<string, Span>();
      for (const statement of program.statements) {
        if (statement instanceof ImportDeclaration) {
          const raw = statement.modulePath;
          declaredImports.add(raw);
          const target = selected.get(raw);
          if (target !== undefined && sources.has(target)) {
            spans.set(target, statement.span);
          }
        }
      }
      selected.forEach((target: string, raw: string) => {
        if (!declaredImports.has(raw)) {
          throw new Error('Unknown supplied import selection: ' + file + ' -> ' + raw);
        }
      });
      programs.set(file, program);
      programSpans.set(file, program.span);
      edges.set(file, Array.from(spans.keys()));
      edgeSpans.set(file, spans);
    }

    diagnostics.push(...ModuleDependencyOrder.importCycleDiagnostics(
      paths, edges, edgeSpans, programSpans));
    if (diagnostics.length > 0) {
      return new SuppliedSourceClosureResult(null, diagnostics);
    }

    const registry = ModuleRegistry.forSuppliedSource(inputs, programs, targets);
    const checkedByModule = new Map<string, CheckResult>();
    const order = ModuleDependencyOrder.initializationOrder(paths, edges);
    for (let i = 0; i < order.length; i++) {
      const file = order[i];
      const checked = registry.checkModule(file);
      diagnostics.push(...checked.diagnostics);
      // Do not consume incomplete exports from a failed provider.
      if (checked.diagnostics.length > 0) {
        return new SuppliedSourceClosureResult(null, diagnostics);
      }
      checkedByModule.set(file, checked);
    }

    const units: SuppliedSourceModule[] = [];
    for (let i = 0; i < inputs.length; i++) {
      const input = inputs[i];
      const file = input.path;
      const parsed = parsedUnits[i];
      const checked = checkedByModule.get(file);
      if (checked === undefined) {
        throw new Error('Incomplete supplied source closure: ' + file);
      }
      const selected = targets.get(file) as Map<string, string>;
      // Missing selections/providers normally fail at the checker (E2003).
      // Guard publication even if checking succeeds without resolving an import.
      for (const statement of parsed.program.statements) {
        if (statement instanceof ImportDeclaration) {
          const target = selected.get(statement.modulePath);
          if (target === undefined || !sources.has(target)) {
            throw new Error('Unsupported supplied import closure: '
              + file + ' -> ' + statement.modulePath);
          }
        }
      }
      units.push(new SuppliedSourceModule(file, input.source, selected, parsed, checked));
    }
    return new SuppliedSourceClosureResult(
      new SuppliedSourceClosure(units), diagnostics);
  }

  modulePaths(): string[] {
    return this.paths.slice();
  }

  moduleOf(path: string): SuppliedSourceModule {
    const unit = this.modules.get(path);
    if (unit === undefined) {
      throw new Error('Unknown supplied source module: ' + path);
    }
    return unit;
  }

  // The effect walker must not turn changed syntax into an apparent proof of
  // absence. Other consumers continue to borrow the original checked AST.
  effectSyntaxMatches(path: string): boolean {
    // Selected call targets and resolved annotations can borrow provider
    // declarations. Validate their syntax too, following the checked inventory.
    const pending: string[] = [path];
    const seen = new Set<string>(pending);
    for (let i = 0; i < pending.length; i++) {
      const current = pending[i];
      const stamp = this.effectSyntax.get(current);
      if (stamp === undefined) return false;
      const unit = this.moduleOf(current);
      if (!stamp.matches(unit.program)) return false;
      unit.imports.forEach((target: string): void => {
        if (seen.has(target)) return;
        seen.add(target);
        pending.push(target);
      });
    }
    return true;
  }

  sourceOf(path: string): string {
    return this.moduleOf(path).source;
  }

  importsOf(path: string): Map<string, string> {
    return this.moduleOf(path).imports;
  }

  programOf(path: string): ProgramNode {
    return this.moduleOf(path).program;
  }

  checkedResultOf(path: string): CheckResult {
    return this.moduleOf(path).checked;
  }

  declarationSymbol(module: string, node: Object): Symbol | null {
    const symbol = this.moduleOf(module).checked.selections.declarations
      .get(node as DeclarationNode);
    return symbol === undefined ? null : symbol;
  }

  identifierSymbol(module: string, node: Object): Symbol | null {
    return this.moduleOf(module).checked.identifierSymbol(node as IdentifierExpr);
  }

  declarationNodeOf(symbol: Symbol): Object | null {
    const occurrences = this.occurrencesByTarget.get(symbol);
    if (occurrences === undefined) {
      return null;
    }
    for (let i = 0; i < occurrences.length; i++) {
      if (occurrences[i].kind === 'declaration') {
        return occurrences[i].node;
      }
    }
    return null;
  }

  // Raw checker selections in map iteration order, not a syntax walk or JVM
  // reference index. Unselected syntax is absent; the index neither classifies
  // reads/writes or dispatch nor creates bindings for fields/function expressions.
  occurrencesOf(module: string): SuppliedSourceOccurrence[] {
    const occurrences = this.occurrencesByModule.get(module);
    if (occurrences === undefined) {
      throw new Error('Unknown supplied source module: ' + module);
    }
    return occurrences.slice();
  }

  occurrencesTargeting(target: Object): SuppliedSourceOccurrence[] {
    const occurrences = this.occurrencesByTarget.get(target);
    return occurrences === undefined ? [] : occurrences.slice();
  }

  private indexOccurrences(unit: SuppliedSourceModule): void {
    const list: SuppliedSourceOccurrence[] = [];
    const add = (kind: string, node: Object, span: Span, target: Object | null): void => {
      const occurrence = new SuppliedSourceOccurrence(unit.path, kind, node, span, target);
      list.push(occurrence);
      if (target !== null) {
        let existing = this.occurrencesByTarget.get(target);
        if (existing === undefined) {
          existing = [];
          this.occurrencesByTarget.set(target, existing);
        }
        existing.push(occurrence);
      }
    };
    const selections = unit.checked.selections;
    selections.declarations.forEach((symbol: Symbol, node: DeclarationNode) => {
      add('declaration', node, declarationSpan(node), symbol);
    });
    unit.checked.resolvedBindings.forEach((symbol: Symbol, node: IdentifierExpr) => {
      add('identifier', node, node.span, symbol);
    });
    selections.members.forEach((target: SelectedTarget, node: MemberAccessExpr) => {
      add('member', node, node.span, target);
    });
    selections.properties.forEach((target: ClassField, node: Property) => {
      add('property', node, node.span, target);
    });
    selections.callees.forEach((target: SelectedTarget, node: CallExpr) => {
      add('callee', node, node.span, target);
    });
    selections.intrinsics.forEach((operation: IntrinsicOperation, node: CallExpr) => {
      add('intrinsic', node, node.span, operation);
    });
    selections.typeTargets.forEach((symbol: Symbol, node: TypeNode) => {
      add('type', node, node.span, symbol);
    });
    selections.namespaceTargets.forEach((symbol: ModuleSymbol, node: QualifiedType) => {
      add('namespace', node, node.span, symbol);
    });
    selections.resolvedAnnotations.forEach((type: DealType, node: TypeNode) => {
      add('annotation', node, node.span, type);
    });
    this.occurrencesByModule.set(unit.path, list);
  }
}

export class SuppliedSourceClosureResult {
  readonly closure: SuppliedSourceClosure | null;
  readonly diagnostics: CompilerDiagnostic[];

  constructor(closure: SuppliedSourceClosure | null, diagnostics: CompilerDiagnostic[]) {
    this.closure = closure;
    this.diagnostics = diagnostics.slice();
  }
}
