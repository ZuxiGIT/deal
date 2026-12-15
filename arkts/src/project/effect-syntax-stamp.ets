// Record only the syntax edges the straight-line effect slice can consume.
// This neither freezes the shared AST nor treats unmodeled syntax as checked.
import {
  AssignmentExpr, AssignmentOperator, Block, CallExpr, ClassDeclaration, ClassField, ExportDeclaration,
  ExpressionNode, ExpressionStatement, FunctionDeclaration, MemberAccessExpr, Parameter, ProgramNode,
  ReturnStatement, StatementNode, ThrowStatement, VariableDeclaration
} from '../ast/nodes';

// Leaf identities (such as parameters and fields) are kept in their parent's
// parts. The effect engine never traverses their annotations or reads spelling.
type SyntaxPart = ProgramNode | StatementNode | ExpressionNode | Parameter | ClassField
  | AssignmentOperator | boolean | null;

function parts(node: SyntaxPart): SyntaxPart[] | null {
  if (node instanceof ProgramNode || node instanceof Block) return node.statements;
  if (node instanceof ExportDeclaration) return [node.declaration];
  if (node instanceof ClassDeclaration) return node.fields;
  if (node instanceof FunctionDeclaration) return [node.body, node.isAsync, node.isExternal, ...node.params];
  if (node instanceof ReturnStatement || node instanceof ExpressionStatement || node instanceof ThrowStatement) {
    return [node.expr];
  }
  if (node instanceof VariableDeclaration) return [node.initializer];
  if (node instanceof MemberAccessExpr) return [node.obj];
  if (node instanceof AssignmentExpr) return [node.target, node.value, node.operator];
  if (node instanceof CallExpr) return [node.callee, ...node.args];
  return null;
}

export class EffectSyntaxStamp {
  private readonly program: ProgramNode;
  private readonly edges = new Map<SyntaxPart, SyntaxPart[]>();

  constructor(program: ProgramNode) {
    this.program = program;
    const pending: SyntaxPart[] = [program];
    const seen = new Set<SyntaxPart>();
    while (pending.length > 0) {
      const node = pending.pop();
      if (node === undefined || seen.has(node)) continue;
      seen.add(node);
      const original = parts(node);
      if (original === null) continue;
      this.edges.set(node, original.slice());
      for (const child of original) pending.push(child);
    }
  }

  matches(program: ProgramNode): boolean {
    if (program !== this.program) return false;
    for (const entry of this.edges.entries()) {
      const current = parts(entry[0]);
      const original = entry[1];
      if (current === null || current.length !== original.length) return false;
      for (let i = 0; i < original.length; i++) {
        if (current[i] !== original[i]) return false;
      }
    }
    return true;
  }
}
