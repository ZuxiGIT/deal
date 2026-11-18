// SemanticIdAllocator — port of the pinned id allocator: dependency order →
// source ordinal → semantic role → synthetic ordinal.

import { BlockId, BindingId, ClassFactoryId, FunctionId, ModuleId, OpId, ValueId } from './ids';
import { AnchorId } from './source-origin';

export class IdRole {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly BLOCK: IdRole = new IdRole('BLOCK');
  static readonly FUNCTION: IdRole = new IdRole('FUNCTION');
  static readonly BINDING: IdRole = new IdRole('BINDING');
  static readonly VALUE: IdRole = new IdRole('VALUE');
  static readonly ANCHOR: IdRole = new IdRole('ANCHOR');
  static readonly OP: IdRole = new IdRole('OP');
  static readonly CLASS_FACTORY: IdRole = new IdRole('CLASS_FACTORY');
  static readonly FUNCTION_ALLOCATION: IdRole = new IdRole('FUNCTION_ALLOCATION');
  static readonly TOKEN: IdRole = new IdRole('TOKEN');

  static readonly VALUES: IdRole[] = [
    IdRole.BLOCK, IdRole.FUNCTION, IdRole.BINDING, IdRole.VALUE, IdRole.ANCHOR, IdRole.OP,
    IdRole.CLASS_FACTORY, IdRole.FUNCTION_ALLOCATION, IdRole.TOKEN
  ];

  ordinal(): number {
    return IdRole.VALUES.indexOf(this);
  }

  toString(): string {
    return this.name;
  }
}

export class FunctionAllocationIdentity {
  readonly id: number;

  constructor(id: number) {
    if (id < 0) {
      throw new Error('id must be >= 0, got ' + id);
    }
    this.id = id;
  }

  toString(): string {
    return 'FunctionAllocationIdentity(' + this.id + ')';
  }
}

export class SemanticIdAllocator {
  private readonly modules: ModuleId[];
  private readonly moduleIndex: Map<string, number>;
  private nextCounter: number = 0;
  private lastModuleIndex: number = -1;
  private lastSourceOrdinal: number = -1;
  private lastRoleOrdinal: number = -1;
  private lastSyntheticOrdinal: number = -1;

  constructor(dependencyOrderedModules: ModuleId[]) {
    if (dependencyOrderedModules === null) {
      throw new Error('dependencyOrderedModules must not be null');
    }
    const copy = dependencyOrderedModules.slice();
    if (copy.length === 0) {
      throw new Error('the allocator requires at least one module');
    }
    const index = new Map<string, number>();
    for (let i = 0; i < copy.length; i++) {
      const module = copy[i];
      if (module === null) {
        throw new Error('modules must not contain null');
      }
      if (index.has(module.path)) {
        throw new Error('duplicate module "' + module.path + '" in the dependency order');
      }
      index.set(module.path, i);
    }
    this.modules = copy;
    this.moduleIndex = index;
  }

  static over(modules: ModuleId[]): SemanticIdAllocator {
    return new SemanticIdAllocator(modules);
  }

  next(module: ModuleId, sourceOrdinal: number, role: IdRole, syntheticOrdinal: number): number {
    if (module === null) {
      throw new Error('module must not be null');
    }
    if (role === null) {
      throw new Error('role must not be null');
    }
    if (sourceOrdinal < 0) {
      throw new Error('sourceOrdinal must be >= 0, got ' + sourceOrdinal);
    }
    if (syntheticOrdinal < 0) {
      throw new Error('syntheticOrdinal must be >= 0, got ' + syntheticOrdinal);
    }
    const index = this.moduleIndex.get(module.path);
    if (index === undefined) {
      throw new Error('module "' + module.path
        + '" is not part of this allocator\'s dependency order ' + this.modules);
    }
    const roleOrdinal = role.ordinal();
    const ordered = index > this.lastModuleIndex
      || (index === this.lastModuleIndex && sourceOrdinal > this.lastSourceOrdinal)
      || (index === this.lastModuleIndex && sourceOrdinal === this.lastSourceOrdinal
        && roleOrdinal > this.lastRoleOrdinal)
      || (index === this.lastModuleIndex && sourceOrdinal === this.lastSourceOrdinal
        && roleOrdinal === this.lastRoleOrdinal
        && syntheticOrdinal > this.lastSyntheticOrdinal);
    if (!ordered) {
      throw new Error('allocation out of the pinned order (dependency order -> source order -> '
        + 'semantic role -> synthetic ordinal): requested (' + module.path + ', '
        + sourceOrdinal + ', ' + role + ', ' + syntheticOrdinal
        + ') after (' + (this.lastModuleIndex < 0 ? '-' : this.modules[this.lastModuleIndex].path)
        + ', ' + this.lastSourceOrdinal + ', '
        + (this.lastRoleOrdinal < 0 ? '-' : IdRole.VALUES[this.lastRoleOrdinal])
        + ', ' + this.lastSyntheticOrdinal + ')');
    }
    this.lastModuleIndex = index;
    this.lastSourceOrdinal = sourceOrdinal;
    this.lastRoleOrdinal = roleOrdinal;
    this.lastSyntheticOrdinal = syntheticOrdinal;
    return this.nextCounter++;
  }

  nextBlockId(module: ModuleId, sourceOrdinal: number, syntheticOrdinal: number): BlockId {
    return new BlockId(this.next(module, sourceOrdinal, IdRole.BLOCK, syntheticOrdinal));
  }

  nextFunctionId(module: ModuleId, sourceOrdinal: number, syntheticOrdinal: number): FunctionId {
    return new FunctionId(this.next(module, sourceOrdinal, IdRole.FUNCTION, syntheticOrdinal));
  }

  nextBindingId(module: ModuleId, sourceOrdinal: number, syntheticOrdinal: number): BindingId {
    return new BindingId(this.next(module, sourceOrdinal, IdRole.BINDING, syntheticOrdinal));
  }

  nextValueId(module: ModuleId, sourceOrdinal: number, syntheticOrdinal: number): ValueId {
    return new ValueId(this.next(module, sourceOrdinal, IdRole.VALUE, syntheticOrdinal));
  }

  nextAnchorId(module: ModuleId, sourceOrdinal: number, syntheticOrdinal: number): AnchorId {
    return new AnchorId(this.next(module, sourceOrdinal, IdRole.ANCHOR, syntheticOrdinal));
  }

  nextOpId(module: ModuleId, sourceOrdinal: number, syntheticOrdinal: number): OpId {
    return new OpId(module, this.next(module, sourceOrdinal, IdRole.OP, syntheticOrdinal));
  }

  nextClassFactoryId(module: ModuleId, sourceOrdinal: number, syntheticOrdinal: number): ClassFactoryId {
    return new ClassFactoryId(this.next(module, sourceOrdinal, IdRole.CLASS_FACTORY, syntheticOrdinal));
  }

  nextAllocationIdentity(module: ModuleId, sourceOrdinal: number,
                         syntheticOrdinal: number): FunctionAllocationIdentity {
    return new FunctionAllocationIdentity(
      this.next(module, sourceOrdinal, IdRole.FUNCTION_ALLOCATION, syntheticOrdinal));
  }

  nextTokenId(module: ModuleId, sourceOrdinal: number, syntheticOrdinal: number): number {
    return this.next(module, sourceOrdinal, IdRole.TOKEN, syntheticOrdinal);
  }
}
