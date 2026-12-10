import { ArrayTypeNode, FunctionTypeNode, NamedType, NullableType, QualifiedType, TypeNode } from '../ast/nodes';

// Canonical SourcePrinter syntax for type annotations only. No name lookup or
// semantic type conversion; async declaration returnType is already the inner
// annotation, whereas an async FunctionTypeNode owns the Promise wrapper.
export function spellType(type: TypeNode, qualifier: ((name: string) => string) | null = null): string {
  if (type instanceof NamedType) return type.name;
  if (type instanceof QualifiedType) {
    return (qualifier === null ? type.moduleName : qualifier(type.moduleName)) + '.' + type.typeName;
  }
  if (type instanceof ArrayTypeNode) {
    return (type.readonly ? 'readonly ' : '') + '(' + spellType(type.elementType, qualifier) + ')[]';
  }
  if (type instanceof NullableType) {
    return '(' + spellType(type.innerType, qualifier) + ') | ' + (type.undefinedMember ? 'undefined' : 'null');
  }
  if (type instanceof FunctionTypeNode) {
    const params: string[] = [];
    for (const parameter of type.params) {
      params.push(parameter.name + ': ' + spellType(parameter.type, qualifier));
    }
    const result = spellType(type.returnType, qualifier);
    return '(' + params.join(', ') + ') => ' + (type.isAsync ? 'Promise<' + result + '>' : result);
  }
  throw new Error('Unsupported type syntax');
}
