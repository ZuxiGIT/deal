// ScalarValue — port of deal.semantic.ir.ScalarValue: the closed canonical
// scalar of CONST (exactly null, undefined, boolean, binary64 number, or
// string). ArkTS represents the sealed family as distinct final classes.

import { SemanticValue } from './ids';

export abstract class ScalarValue implements SemanticValue {
}

export class ScalarNull extends ScalarValue {
  static readonly INSTANCE: ScalarNull = new ScalarNull();
}

export class ScalarUndefined extends ScalarValue {
  static readonly INSTANCE: ScalarUndefined = new ScalarUndefined();
}

export class ScalarBoolean extends ScalarValue {
  readonly value: boolean;

  constructor(value: boolean) {
    super();
    this.value = value;
  }
}

export class ScalarNumber extends ScalarValue {
  readonly value: number;

  constructor(value: number) {
    super();
    this.value = value;
  }
}

export class ScalarString extends ScalarValue {
  readonly value: string;

  constructor(value: string) {
    super();
    if (value === null) {
      throw new Error('value must not be null');
    }
    this.value = value;
  }
}
