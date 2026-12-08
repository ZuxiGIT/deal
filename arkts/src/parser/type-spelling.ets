import { ArrayTypeNode, FunctionTypeNode, NamedType, NullableType, QualifiedType, TypeNode } from '../ast/nodes';

// Canonical SourcePrinter syntax for type annotations only. No name lookup or
// semantic type conversion; async declaration returnType is already the inner
// annotation, whereas an async FunctionTypeNode owns the Promise wrapper.
export function spellType(type: TypeNode): string {
  if (type instanceof NamedType) return type.name;
  if (type instanceof QualifiedType) return type.moduleName + '.' + type.typeName;
  if (type instanceof ArrayTypeNode) {
    return (type.readonly ? 'readonly ' : '') + '(' + spellType(type.elementType) + ')[]';
  }
  if (type instanceof NullableType) {
    return '(' + spellType(type.innerType) + ') | ' + (type.undefinedMember ? 'undefined' : 'null');
  }
  if (type instanceof FunctionTypeNode) {
    const params: string[] = [];
    for (const parameter of type.params) {
      params.push(parameter.name + ': ' + spellType(parameter.type));
    }
    const result = spellType(type.returnType);
    return '(' + params.join(', ') + ') => ' + (type.isAsync ? 'Promise<' + result + '>' : result);
  }
  throw new Error('Unsupported type syntax');
}
