export class MissingSymbol {
  readonly kind: string;
  readonly name: string;
  readonly namespace: string;
  readonly constraints: string[];

  constructor(kind: string, name: string, namespace: string, constraints: string[]) {
    if (kind === null || kind.length === 0 || name === null || name.length === 0
        || namespace === null) {
      throw new Error('Missing-symbol facts require kind, name and namespace');
    }
    if (constraints === null) {
      throw new Error('constraints');
    }
    this.kind = kind;
    this.name = name;
    this.namespace = namespace;
    this.constraints = constraints.slice();
  }
}
