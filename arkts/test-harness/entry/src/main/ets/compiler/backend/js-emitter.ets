// JS emitter — port of deal.deal.codegen.js. The byte-parity target.
//
// This is the hardest parity surface: identical module layout, identical
// $sN/$gN local allocation, identical comments and formatting, and the
// identical source-map sidecar. Any cosmetic divergence fails the parity gate.

import { IrNode } from '../semantic/ir';

export interface EmittedModule {
  modulePath: string;
  js: string;
}

export function emit(ir: IrNode[]): EmittedModule[] {
  throw new Error('JS emitter not implemented — phase 4 of arkts/MILESTONE.md; nodes=' + ir.length);
}
