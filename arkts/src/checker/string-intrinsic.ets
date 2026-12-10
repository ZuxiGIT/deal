// Bounded port of the v1.6 StringIntrinsic predicate, search and case families.
import { TypeFunc, TypeString, TypeNumber, TypeBoolean } from '../types/types';
import { IntrinsicOperation } from './intrinsic-operation';

export class StringIntrinsic {
  readonly member: string;

  private constructor(member: string) {
    this.member = member;
  }

  static readonly INDEX_OF: StringIntrinsic = new StringIntrinsic('indexOf');
  static readonly LAST_INDEX_OF: StringIntrinsic = new StringIntrinsic('lastIndexOf');
  static readonly TO_LOWER_CASE: StringIntrinsic = new StringIntrinsic('toLowerCase');
  static readonly TO_UPPER_CASE: StringIntrinsic = new StringIntrinsic('toUpperCase');
  static readonly INCLUDES: StringIntrinsic = new StringIntrinsic('includes');
  static readonly STARTS_WITH: StringIntrinsic = new StringIntrinsic('startsWith');
  static readonly ENDS_WITH: StringIntrinsic = new StringIntrinsic('endsWith');
  static readonly REPLACE: StringIntrinsic = new StringIntrinsic('replace');

  operation(): IntrinsicOperation {
    if (this === StringIntrinsic.INDEX_OF) return IntrinsicOperation.STRING_INDEX_OF;
    if (this === StringIntrinsic.LAST_INDEX_OF) return IntrinsicOperation.STRING_LAST_INDEX_OF;
    if (this === StringIntrinsic.TO_LOWER_CASE) return IntrinsicOperation.STRING_TO_LOWER_CASE;
    if (this === StringIntrinsic.TO_UPPER_CASE) return IntrinsicOperation.STRING_TO_UPPER_CASE;
    if (this === StringIntrinsic.INCLUDES) return IntrinsicOperation.STRING_INCLUDES;
    if (this === StringIntrinsic.STARTS_WITH) return IntrinsicOperation.STRING_STARTS_WITH;
    if (this === StringIntrinsic.REPLACE) return IntrinsicOperation.STRING_REPLACE;
    return IntrinsicOperation.STRING_ENDS_WITH;
  }

  signature(arity: number): TypeFunc {
    if (this === StringIntrinsic.TO_LOWER_CASE || this === StringIntrinsic.TO_UPPER_CASE) {
      return new TypeFunc([], TypeString.INSTANCE, false);
    }
    if (this === StringIntrinsic.REPLACE) {
      return new TypeFunc([TypeString.INSTANCE, TypeString.INSTANCE], TypeString.INSTANCE, false);
    }
    const result = this === StringIntrinsic.INDEX_OF || this === StringIntrinsic.LAST_INDEX_OF
      ? TypeNumber.INSTANCE : TypeBoolean.INSTANCE;
    return new TypeFunc(arity === 2 ? [TypeString.INSTANCE, TypeNumber.INSTANCE]
      : [TypeString.INSTANCE], result, false);
  }

  static forMember(member: string): StringIntrinsic | null {
    if (member === 'indexOf') return StringIntrinsic.INDEX_OF;
    if (member === 'lastIndexOf') return StringIntrinsic.LAST_INDEX_OF;
    if (member === 'toLowerCase') return StringIntrinsic.TO_LOWER_CASE;
    if (member === 'toUpperCase') return StringIntrinsic.TO_UPPER_CASE;
    if (member === 'includes') return StringIntrinsic.INCLUDES;
    if (member === 'startsWith') return StringIntrinsic.STARTS_WITH;
    if (member === 'endsWith') return StringIntrinsic.ENDS_WITH;
    if (member === 'replace') return StringIntrinsic.REPLACE;
    return null;
  }
}
