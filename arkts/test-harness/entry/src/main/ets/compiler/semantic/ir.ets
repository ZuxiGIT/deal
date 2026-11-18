// Semantic IR — port of deal.deal.semantic (lowerer + CanonicalJson IR).
//
// The JS backend renders this IR, so the IR shape is part of the parity
// surface: canonical ordering, numeric keys, and the release profile
// (V1_5_ACTIVE) must match the JVM lowerer exactly.

export interface IrNode {
  kind: string;
}

export function lower(checkedProgram: Object): IrNode[] {
  throw new Error('Semantic lowerer not implemented — phase 3 of arkts/MILESTONE.md');
}
