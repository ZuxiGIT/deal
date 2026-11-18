// Semantic IR identity surface — port of deal.semantic.ir semantic id/value
// families. Ids are immutable value records over non-negative numeric ids or
// a module path; ArkTS represents them as final classes with readonly fields.

export interface SemanticId {
}

export interface SemanticValue {
}

// A stable value identity, globally unique within one lowered project.
export class ValueId implements SemanticId, SemanticValue {
  readonly id: number;

  constructor(id: number) {
    if (id < 0) {
      throw new Error('id must be >= 0, got ' + id);
    }
    this.id = id;
  }

  toString(): string {
    return 'ValueId(' + this.id + ')';
  }
}

// A stable binding identity, globally unique within one lowered project.
export class BindingId implements SemanticId {
  readonly id: number;

  constructor(id: number) {
    if (id < 0) {
      throw new Error('id must be >= 0, got ' + id);
    }
    this.id = id;
  }

  toString(): string {
    return 'BindingId(' + this.id + ')';
  }
}

// A stable structured-block identity, globally unique within one lowered project.
export class BlockId implements SemanticId {
  readonly id: number;

  constructor(id: number) {
    if (id < 0) {
      throw new Error('id must be >= 0, got ' + id);
    }
    this.id = id;
  }

  toString(): string {
    return 'BlockId(' + this.id + ')';
  }
}

// A stable function identity, globally unique within one lowered project.
export class FunctionId implements SemanticId {
  readonly id: number;

  constructor(id: number) {
    if (id < 0) {
      throw new Error('id must be >= 0, got ' + id);
    }
    this.id = id;
  }

  toString(): string {
    return 'FunctionId(' + this.id + ')';
  }
}

// A stable module identity: the dotted module path (e.g. "a.b", "std/time").
export class ModuleId implements SemanticId {
  readonly path: string;

  constructor(path: string) {
    if (path === null) {
      throw new Error('path must not be null');
    }
    if (path.length === 0) {
      throw new Error('module path must not be empty');
    }
    this.path = path;
  }

  toString(): string {
    return this.path;
  }
}

// A stable operation identity carrying its module.
export class OpId implements SemanticId {
  readonly module: ModuleId;
  readonly id: number;

  constructor(module: ModuleId, id: number) {
    if (module === null) {
      throw new Error('module must not be null');
    }
    if (id < 0) {
      throw new Error('id must be >= 0, got ' + id);
    }
    this.module = module;
    this.id = id;
  }

  toString(): string {
    return 'OpId(' + this.module + '#' + this.id + ')';
  }
}

// A stable class identity with the canonical text @modulePath/ClassName.
export class ClassId implements SemanticId {
  private static readonly ERROR_NAME: string = 'Error';

  static readonly ERROR: ClassId = new ClassId('', ClassId.ERROR_NAME);

  readonly modulePath: string;
  readonly name: string;

  constructor(modulePath: string, name: string) {
    if (modulePath === null) {
      throw new Error('modulePath must not be null');
    }
    if (name === null) {
      throw new Error('name must not be null');
    }
    if (name.length === 0) {
      throw new Error('class name must not be empty');
    }
    if (modulePath.length === 0 && name !== ClassId.ERROR_NAME) {
      throw new Error("an empty module path is the builtin module, whose only class is 'Error': got '" + name + "'");
    }
    this.modulePath = modulePath;
    this.name = name;
  }

  text(): string {
    if (this.modulePath.length === 0) {
      return this.name;
    }
    return '@' + this.modulePath + '/' + this.name;
  }

  toString(): string {
    return this.text();
  }
}

// A stable class-factory identity: the exported class construction entry.
export class ClassFactoryId implements SemanticId {
  readonly id: number;

  constructor(id: number) {
    if (id < 0) {
      throw new Error('id must be >= 0, got ' + id);
    }
    this.id = id;
  }

  toString(): string {
    return 'ClassFactoryId(' + this.id + ')';
  }
}
