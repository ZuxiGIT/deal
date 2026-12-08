// The frozen graph's shared Kahn sweep: complete discovery order first,
// implementation filtering only after ordering. No filesystem policy lives here.
import { Span } from '../ast/nodes';
import { CompilerDiagnostic } from '../diagnostics/compiler-diagnostic';
import { DiagnosticCode } from '../diagnostics/diagnostic-code';
import { DiagnosticFacts, CycleEdge, CycleContext } from '../diagnostics/diagnostic-facts';
import { DiagnosticRange } from '../diagnostics/range';

export class ModuleDependencyOrder {
  static importCycles(nodes: string[], edges: Map<string, string[]>): string[][] {
    const index = new Map<string, number>();
    const lowlink = new Map<string, number>();
    const stack: string[] = [];
    const onStack = new Set<string>();
    const components: string[][] = [];
    let counter = 0;
    const visit = (node: string): void => {
      index.set(node, counter);
      lowlink.set(node, counter++);
      stack.push(node);
      onStack.add(node);
      const targets = edges.get(node);
      if (targets !== undefined) {
        for (let i = 0; i < targets.length; i++) {
          const target = targets[i];
          if (!nodes.includes(target)) { continue; }
          if (!index.has(target)) {
            visit(target);
            lowlink.set(node, Math.min(lowlink.get(node) as number, lowlink.get(target) as number));
          } else if (onStack.has(target)) {
            lowlink.set(node, Math.min(lowlink.get(node) as number, index.get(target) as number));
          }
        }
      }
      if (lowlink.get(node) === index.get(node)) {
        const members: string[] = [];
        let member: string;
        do {
          member = stack.pop() as string;
          onStack.delete(member);
          members.push(member);
        } while (member !== node);
        const ordered = nodes.filter((candidate: string) => members.includes(candidate));
        if (ordered.length > 1 || (edges.get(node) !== undefined && (edges.get(node) as string[]).includes(node))) {
          components.push(ordered);
        }
      }
    };
    for (let i = 0; i < nodes.length; i++) {
      if (!index.has(nodes[i])) { visit(nodes[i]); }
    }
    components.sort((left: string[], right: string[]) => nodes.indexOf(left[0]) - nodes.indexOf(right[0]));
    return components;
  }

  static cyclePath(members: string[], edges: Map<string, string[]>): string[] {
    if (members.length === 0) { return []; }
    const start = members[0];
    const parent = new Map<string, string>();
    const seen = new Set<string>([start]);
    const queue: string[] = [start];
    let closing: string | null = null;
    for (let cursor = 0; cursor < queue.length && closing === null; cursor++) {
      const node = queue[cursor];
      const targets = edges.get(node);
      if (targets === undefined) { continue; }
      for (let i = 0; i < targets.length; i++) {
        const target = targets[i];
        if (!members.includes(target)) { continue; }
        if (target === start) { closing = node; break; }
        if (!seen.has(target)) {
          seen.add(target);
          parent.set(target, node);
          queue.push(target);
        }
      }
    }
    if (closing === null) { return members.concat([start]); }
    const path: string[] = [];
    let cursor: string | undefined = closing;
    while (cursor !== undefined) {
      path.unshift(cursor);
      cursor = parent.get(cursor);
    }
    path.push(start);
    return path;
  }

  static importCycleDiagnostics(nodes: string[], edges: Map<string, string[]>,
                                 edgeSpans: Map<string, Map<string, Span>>,
                                 programSpans: Map<string, Span>): CompilerDiagnostic[] {
    const diagnostics: CompilerDiagnostic[] = [];
    const components = ModuleDependencyOrder.importCycles(nodes, edges);
    for (let i = 0; i < components.length; i++) {
      const cycle = ModuleDependencyOrder.cyclePath(components[i], edges);
      let anchor: Span | undefined = undefined;
      for (let j = 0; j < cycle.length; j++) {
        const spans = edgeSpans.get(cycle[j]);
        let targetsMember = false;
        if (spans !== undefined) {
          spans.forEach((span: Span, target: string) => {
            if (!targetsMember && cycle.includes(target)) {
              targetsMember = true;
              anchor = span;
            }
          });
        }
        if (targetsMember) {
          if (anchor === undefined) { anchor = programSpans.get(cycle[j]); }
          break;
        }
      }
      const message = 'Circular import: ' + cycle.join(' -> ');
      const selected = anchor as Span | undefined;
      let diagnostic = selected === undefined
        ? CompilerDiagnostic.error(DiagnosticCode.E2005, message,
          DiagnosticRange.synthetic(cycle.length === 0 ? '' : cycle[0])).withNote(
            'missing anchor: import declaration closing the module cycle ' + cycle.join(' -> '), null)
        : CompilerDiagnostic.error(DiagnosticCode.E2005, message, selected.range());
      const witness: CycleEdge[] = [];
      const count = Math.max(0, cycle.length - 1);
      for (let j = 0; j < Math.min(count, 32); j++) {
        const span = edgeSpans.get(cycle[j])?.get(cycle[j + 1]);
        witness.push(new CycleEdge(cycle[j], cycle[j + 1], span === undefined ? null : span.range()));
      }
      diagnostic = diagnostic.withFacts(new DiagnosticFacts('module.import-cycle', 'module.graph',
        'acyclic import graph', 'closed import cycle', [
          'Inspect the witnessed imports and choose an intended dependency restructuring; no edge removal is authorized.'
        ]).withCycle(new CycleContext(witness, count, count > 32)));
      diagnostics.push(diagnostic);
    }
    return diagnostics;
  }

  static initializationOrder(nodes: string[], edges: Map<string, string[]>): string[] {
    const nodeSet = new Set<string>(nodes);
    const remaining = new Set<string>(nodes);
    const admitted = new Set<string>();
    const order: string[] = [];
    while (remaining.size > 0) {
      let progress = false;
      for (let i = 0; i < nodes.length; i++) {
        const node = nodes[i];
        if (!remaining.has(node)) { continue; }
        const dependencies = edges.get(node);
        let ready = true;
        if (dependencies !== undefined) {
          for (let j = 0; j < dependencies.length; j++) {
            if (nodeSet.has(dependencies[j]) && !admitted.has(dependencies[j])) {
              ready = false;
              break;
            }
          }
        }
        if (ready) {
          order.push(node);
          admitted.add(node);
          remaining.delete(node);
          progress = true;
        }
      }
      if (!progress) {
        throw new Error('dependency ordering requires an acyclic import graph'
          + ' (every multi-module SCC and self-import is rejected with E2005 before ordering);'
          + ' remaining modules: [' + Array.from(remaining).join(', ') + ']');
      }
    }
    return order;
  }
}
