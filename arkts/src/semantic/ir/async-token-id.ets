// AsyncTokenId — port of deal.semantic.ir.AsyncTokenId: the closed async-token
// identity family (canonical or alias).

import { SemanticId, SemanticValue } from './ids';

export class AsyncTokenOwner {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly DEAL_BODY_TASK: AsyncTokenOwner = new AsyncTokenOwner('DEAL_BODY_TASK');
  static readonly HOST_OPERATION: AsyncTokenOwner = new AsyncTokenOwner('HOST_OPERATION');

  toString(): string {
    return this.name;
  }
}

export class AsyncLinkKind {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly EXTERNAL_LINK: AsyncLinkKind = new AsyncLinkKind('EXTERNAL_LINK');
  static readonly ADAPTER_INNER: AsyncLinkKind = new AsyncLinkKind('ADAPTER_INNER');

  toString(): string {
    return this.name;
  }
}

export abstract class AsyncTokenId implements SemanticId, SemanticValue {
  abstract tokenId(): number;
}

export class AsyncTokenCanonical extends AsyncTokenId {
  readonly id: number;
  readonly owner: AsyncTokenOwner;

  constructor(id: number, owner: AsyncTokenOwner) {
    super();
    if (id < 0) {
      throw new Error('tokenId must be >= 0, got ' + id);
    }
    if (owner === null) {
      throw new Error('owner must not be null');
    }
    this.id = id;
    this.owner = owner;
  }

  tokenId(): number {
    return this.id;
  }

  toString(): string {
    return 'CanonicalToken(' + this.id + ', ' + this.owner + ')';
  }
}

export class AsyncTokenAlias extends AsyncTokenId {
  readonly id: number;
  readonly referent: AsyncTokenId;
  readonly linkKind: AsyncLinkKind;

  constructor(id: number, referent: AsyncTokenId, linkKind: AsyncLinkKind) {
    super();
    if (id < 0) {
      throw new Error('tokenId must be >= 0, got ' + id);
    }
    if (referent === null) {
      throw new Error('referent must not be null');
    }
    if (linkKind === null) {
      throw new Error('linkKind must not be null');
    }
    this.id = id;
    this.referent = referent;
    this.linkKind = linkKind;
  }

  tokenId(): number {
    return this.id;
  }

  toString(): string {
    return 'AliasToken(' + this.id + ' -> ' + this.referent + ', ' + this.linkKind + ')';
  }
}
