// Bounded direct-only namespace signatures from the frozen BuiltinCall catalog.
// This catalog does not create bindings, exports, or first-class function values.
import { DealType, TypeBoolean, TypeFunc, TypeNumber, TypeUnknown } from '../types/types';
import { IntrinsicOperation } from './intrinsic-operation';

export class BuiltinNamespaceCall {
  readonly namespace: string;
  readonly member: string;
  readonly operation: IntrinsicOperation;
  readonly signature: TypeFunc;

  private constructor(namespace: string, member: string, operation: IntrinsicOperation,
                      parameters: DealType[], result: DealType) {
    this.namespace = namespace;
    this.member = member;
    this.operation = operation;
    this.signature = new TypeFunc(parameters, result, false);
  }

  private static readonly ENTRIES: BuiltinNamespaceCall[] = [
    new BuiltinNamespaceCall('Math', 'floor', IntrinsicOperation.MATH_FLOOR,
      [TypeNumber.INSTANCE], TypeNumber.INSTANCE),
    new BuiltinNamespaceCall('Math', 'ceil', IntrinsicOperation.MATH_CEIL,
      [TypeNumber.INSTANCE], TypeNumber.INSTANCE),
    new BuiltinNamespaceCall('Math', 'sqrt', IntrinsicOperation.MATH_SQRT,
      [TypeNumber.INSTANCE], TypeNumber.INSTANCE),
    new BuiltinNamespaceCall('Math', 'abs', IntrinsicOperation.MATH_ABS,
      [TypeNumber.INSTANCE], TypeNumber.INSTANCE),
    new BuiltinNamespaceCall('Math', 'min', IntrinsicOperation.MATH_MIN,
      [TypeNumber.INSTANCE, TypeNumber.INSTANCE], TypeNumber.INSTANCE),
    new BuiltinNamespaceCall('Math', 'max', IntrinsicOperation.MATH_MAX,
      [TypeNumber.INSTANCE, TypeNumber.INSTANCE], TypeNumber.INSTANCE),
    new BuiltinNamespaceCall('Math', 'pow', IntrinsicOperation.MATH_POW,
      [TypeNumber.INSTANCE, TypeNumber.INSTANCE], TypeNumber.INSTANCE),
    new BuiltinNamespaceCall('Math', 'round', IntrinsicOperation.MATH_ROUND,
      [TypeNumber.INSTANCE], TypeNumber.INSTANCE),
    new BuiltinNamespaceCall('Date', 'now', IntrinsicOperation.DATE_NOW,
      [], TypeNumber.INSTANCE),
    new BuiltinNamespaceCall('Array', 'isArray', IntrinsicOperation.ARRAY_IS_ARRAY,
      [TypeUnknown.INSTANCE], TypeBoolean.INSTANCE),
    new BuiltinNamespaceCall('Array', 'from', IntrinsicOperation.ARRAY_FROM,
      [TypeUnknown.INSTANCE, TypeUnknown.INSTANCE], TypeUnknown.INSTANCE)
  ];

  static resolve(namespace: string, member: string): BuiltinNamespaceCall | null {
    for (const entry of BuiltinNamespaceCall.ENTRIES) {
      if (entry.namespace === namespace && entry.member === member) return entry;
    }
    return null;
  }
}
