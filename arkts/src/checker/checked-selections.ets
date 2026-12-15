// Producer-owned occurrence facts. Native Map keys retain object identity; no
// structural/string keys. These are copied publication maps, not an immutable
// snapshot substrate (readonly fields do not make Map contents immutable).
import { CallExpr, ClassField, FunctionExpr, MemberAccessExpr, Parameter, Property, QualifiedType,
  StatementNode, TypeNode } from '../ast/nodes';
import { DealType } from '../types/types';
import { IntrinsicOperation } from './intrinsic-operation';
import { ModuleSymbol, Symbol } from './symbols';

export type SelectedTarget = Symbol | ClassField | FunctionExpr;
export type DeclarationNode = StatementNode | Parameter;

export class CheckedSelections {
  readonly intrinsics: Map<CallExpr, IntrinsicOperation>;
  readonly members: Map<MemberAccessExpr, SelectedTarget>;
  readonly typeTargets: Map<TypeNode, Symbol>;
  readonly namespaceTargets: Map<QualifiedType, ModuleSymbol>;
  readonly resolvedAnnotations: Map<TypeNode, DealType>;
  readonly callees: Map<CallExpr, SelectedTarget>;
  readonly declarations: Map<DeclarationNode, Symbol>;
  readonly properties: Map<Property, ClassField>;

  constructor(intrinsics: Map<CallExpr, IntrinsicOperation> = new Map<CallExpr, IntrinsicOperation>(),
              members: Map<MemberAccessExpr, SelectedTarget> = new Map<MemberAccessExpr, SelectedTarget>(),
              typeTargets: Map<TypeNode, Symbol> = new Map<TypeNode, Symbol>(),
              namespaceTargets: Map<QualifiedType, ModuleSymbol> = new Map<QualifiedType, ModuleSymbol>(),
              resolvedAnnotations: Map<TypeNode, DealType> = new Map<TypeNode, DealType>(),
              callees: Map<CallExpr, SelectedTarget> = new Map<CallExpr, SelectedTarget>(),
              declarations: Map<DeclarationNode, Symbol> = new Map<DeclarationNode, Symbol>(),
              properties: Map<Property, ClassField> = new Map<Property, ClassField>()) {
    this.intrinsics = new Map<CallExpr, IntrinsicOperation>(intrinsics);
    this.members = new Map<MemberAccessExpr, SelectedTarget>(members);
    this.typeTargets = new Map<TypeNode, Symbol>(typeTargets);
    this.namespaceTargets = new Map<QualifiedType, ModuleSymbol>(namespaceTargets);
    this.resolvedAnnotations = new Map<TypeNode, DealType>(resolvedAnnotations);
    this.callees = new Map<CallExpr, SelectedTarget>(callees);
    this.declarations = new Map<DeclarationNode, Symbol>(declarations);
    this.properties = new Map<Property, ClassField>(properties);
  }
}
