import { UiSyntaxView, UiSyntaxNode, UiSyntaxCall, UiSyntaxWhen, UiSyntaxForEach } from './syntax-views';
import { UiSyntaxParameter } from './syntax-parameters';

export class UiSyntaxParameterFact {
  readonly name: string;
  readonly type: string;

  constructor(name: string, type: string) {
    this.name = name;
    this.type = type;
  }
}

export class UiSyntaxViewFacts {
  readonly name: string;
  readonly exported: boolean;
  readonly root: boolean;
  readonly elements: string[];
  readonly children: string[];
  readonly sections: number;
  readonly parameters: UiSyntaxParameterFact[];

  constructor(view: UiSyntaxView, elements: string[], children: string[], sections: number) {
    this.name = view.name;
    this.exported = view.exported;
    this.root = view.root;
    this.elements = elements.slice();
    this.children = children.slice();
    this.sections = sections;
    this.parameters = view.parameters.map((p: UiSyntaxParameter): UiSyntaxParameterFact => new UiSyntaxParameterFact(p.name, p.type.name));
  }
}

// Mirror FragmentRegions.viewFacts. The first top-level call and its immediate
// children are at root level; structural nodes do not introduce a level.
// Sections stop the section count, not the element traversal.
function visit(node: UiSyntaxNode, all: string[], top: string[], direct: boolean,
               countSections: boolean, root: boolean): number {
  if (node instanceof UiSyntaxCall) {
    all.push(node.name);
    if (direct) top.push(node.name);
    const section: boolean = node.name.substring(node.name.lastIndexOf('.') + 1) === 'Section';
    let count: number = countSections && section ? 1 : 0;
    if (node.body !== null) {
      for (const child of node.body.nodes) count += visit(child, all, top, root, countSections && !section, false);
    }
    return count;
  }
  let count: number = 0;
  if (node instanceof UiSyntaxWhen) {
    for (const child of node.thenBody.nodes) count += visit(child, all, top, direct, countSections, false);
    if (node.elseBody !== null) {
      for (const child of node.elseBody.nodes) count += visit(child, all, top, direct, countSections, false);
    }
  } else if (node instanceof UiSyntaxForEach) {
    for (const child of node.body.nodes) count += visit(child, all, top, direct, countSections, false);
  } else {
    throw new Error('Unexpected syntax node');
  }
  return count;
}

export function uiSyntaxViewFacts(view: UiSyntaxView): UiSyntaxViewFacts {
  const all: string[] = [];
  const top: string[] = [];
  let sections: number = 0;
  for (let i: number = 0; i < view.body.nodes.length; i++) {
    const node = view.body.nodes[i];
    sections += visit(node, all, top, true, true, i === 0 && node instanceof UiSyntaxCall);
  }
  return new UiSyntaxViewFacts(view, all, top, sections);
}
