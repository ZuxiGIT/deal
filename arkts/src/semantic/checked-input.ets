// Checked input + descriptor service — the lowerer's input contract and the
// checker-type → runtime-descriptor bridge.

import { ProgramNode } from '../ast/nodes';
import { CheckResult } from '../checker/check-result';
import { ModuleId } from './ir/ids';
import {
  ModuleIdentityBuiltin, ModuleIdentityExternal, ModuleIdentityProject, CanonicalClassIdentity
} from '../identity/identity';
import {
  TypeClass, TypeFunc, TypeArray, TypeNull, TypeUndefined, TypeUnknown, TypeVoid, TypeNever,
  TypeBoolean, TypeNumber, TypeString, TypeTable, TypeErrorType, TypeNullable, DealType
} from '../types/types';
import {
  DescNull, DescUndefined, DescUnknown, DescVoid, DescNever, DescBoolean, DescNumber, DescString,
  DescTable, DescClass, DescArray, DescNullable, DescFunc, RuntimeDescriptor
} from './ir/runtime-descriptor';
import { ClassId } from './ir/ids';
import { ExportInterface, ResolvedImport } from './ir/module-tail';

export class CheckedModuleKind {
  readonly name: string;

  private constructor(name: string) {
    this.name = name;
  }

  static readonly IMPLEMENTATION: CheckedModuleKind = new CheckedModuleKind('IMPLEMENTATION');
  static readonly DECLARATION: CheckedModuleKind = new CheckedModuleKind('DECLARATION');

  toString(): string {
    return this.name;
  }
}

export class CheckedModuleInput {
  readonly moduleId: ModuleId;
  readonly sourceId: string;
  readonly ast: ProgramNode;
  readonly checks: CheckResult | null;
  readonly imports: ResolvedImport[];
  readonly exports: ExportInterface[];
  readonly kind: CheckedModuleKind;

  constructor(moduleId: ModuleId, sourceId: string, ast: ProgramNode,
              checks: CheckResult | null, imports: ResolvedImport[],
              exports: ExportInterface[], kind: CheckedModuleKind) {
    if (moduleId === null) {
      throw new Error('moduleId must not be null');
    }
    if (sourceId === null) {
      throw new Error('sourceId must not be null');
    }
    if (ast === null) {
      throw new Error('ast must not be null');
    }
    if (kind === null) {
      throw new Error('kind must not be null');
    }
    if (kind === CheckedModuleKind.IMPLEMENTATION) {
      if (checks === null) {
        throw new Error('an IMPLEMENTATION input entry must carry its CheckResult (producer defect)');
      }
    } else {
      if (checks !== null) {
        throw new Error('the parent-pinned DECLARATION input kind has no producer: a DECLARATION '
          + 'entry must carry no CheckResult');
      }
    }
    this.moduleId = moduleId;
    this.sourceId = sourceId;
    this.ast = ast;
    this.checks = checks;
    this.imports = imports.slice();
    this.exports = exports.slice();
    this.kind = kind;
  }
}

export class DescriptorDefect extends Error {
  constructor(message: string) {
    super(message);
  }
}

export class DescriptorService {
  static readonly DESCRIPTOR_UNREPRESENTABLE: string = 'DESCRIPTOR_UNREPRESENTABLE';

  static describe(type: DealType): RuntimeDescriptor {
    if (type === null) {
      throw new Error('type must not be null');
    }
    if (type instanceof TypeNull) {
      return DescNull.INSTANCE;
    }
    if (type instanceof TypeUndefined) {
      return DescUndefined.INSTANCE;
    }
    if (type instanceof TypeUnknown) {
      return DescUnknown.INSTANCE;
    }
    if (type instanceof TypeVoid) {
      return DescVoid.INSTANCE;
    }
    if (type instanceof TypeNever) {
      return DescNever.INSTANCE;
    }
    if (type instanceof TypeBoolean) {
      return DescBoolean.INSTANCE;
    }
    if (type instanceof TypeNumber) {
      return DescNumber.INSTANCE;
    }
    if (type instanceof TypeString) {
      return DescString.INSTANCE;
    }
    if (type instanceof TypeTable) {
      return type === TypeTable.STRING ? DescTable.STRING : DescTable.INSTANCE;
    }
    if (type instanceof TypeErrorType) {
      throw new DescriptorDefect(
        'Type.Error reached a descriptor-production position: the internal checker '
        + 'sentinel has no RuntimeDescriptor member in deal.semantic-ir/2 and is '
        + 'excluded from common units');
    }
    if (type instanceof TypeClass) {
      return DescriptorService.describeClass(type as TypeClass);
    }
    if (type instanceof TypeArray) {
      return new DescArray(DescriptorService.describe((type as TypeArray).element), type.readonly);
    }
    if (type instanceof TypeNullable) {
      const n = type as TypeNullable;
      return new DescNullable(DescriptorService.describe(n.inner), n.admitsNull, n.admitsUndefined);
    }
    if (type instanceof TypeFunc) {
      const f = type as TypeFunc;
      const params: RuntimeDescriptor[] = [];
      for (let i = 0; i < f.paramTypes.length; i++) {
        params.push(DescriptorService.describe(f.paramTypes[i]));
      }
      return new DescFunc(params, DescriptorService.describe(f.returnType), f.isAsync);
    }
    throw new DescriptorDefect('unexpected checked type shape');
  }

  private static describeClass(cls: TypeClass): DescClass {
    if (cls.identity.moduleIdentity instanceof ModuleIdentityBuiltin
        && cls.name !== 'Error') {
      throw new DescriptorDefect(
        "builtin class '" + cls.name + "' has no canonical descriptor: "
        + 'the builtin module declares only the intrinsic \'Error\' class '
        + '(internal invariant violation)');
    }
    return new DescClass(new ClassId(DescriptorService.semanticModulePath(cls.identity), cls.name));
  }

  static semanticModulePath(identity: CanonicalClassIdentity): string {
    const moduleIdentity = identity.moduleIdentity;
    if (moduleIdentity instanceof ModuleIdentityBuiltin) {
      return '';
    }
    if (moduleIdentity instanceof ModuleIdentityExternal) {
      return '$external/' + (moduleIdentity as ModuleIdentityExternal).rawImportSpecifier;
    }
    if (moduleIdentity instanceof ModuleIdentityProject) {
      const project = (moduleIdentity as ModuleIdentityProject).projectIdentity;
      let sb = project.configuredRootText;
      for (let i = 0; i < project.relativeModuleComponents.length; i++) {
        sb += '/' + project.relativeModuleComponents[i];
      }
      return sb;
    }
    throw new DescriptorDefect('unexpected module identity shape');
  }
}
