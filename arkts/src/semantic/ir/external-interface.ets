// External module interfaces — port of ExternalModuleInterface,
// ProjectInterfaceIndex, and the per-entry interface records.

import { ClassFactoryId, ClassId, ModuleId } from './ids';
import { CanonicalJson, CanonicalValue } from './canonical-json';
import {
  ExternalModuleKind, InitializationMode, ResolvedImport, ExportInterface, FieldInterface
} from './module-tail';
import { semanticIdJson } from './semantic-id-json';

export class ClassInterface {
  readonly classId: ClassId;
  readonly fields: FieldInterface[];
  readonly constructionEntry: ClassFactoryId;

  constructor(classId: ClassId, fields: FieldInterface[], constructionEntry: ClassFactoryId) {
    if (classId === null) {
      throw new Error('classId must not be null');
    }
    if (constructionEntry === null) {
      throw new Error('constructionEntry must not be null');
    }
    this.classId = classId;
    this.fields = fields.slice();
    this.constructionEntry = constructionEntry;
  }

  toCanonicalJson(): CanonicalValue {
    const fieldJsons: CanonicalValue[] = [];
    for (let i = 0; i < this.fields.length; i++) {
      fieldJsons.push(this.fields[i].toCanonicalJson());
    }
    return CanonicalJson.obj([
      CanonicalJson.e('classId', semanticIdJson(this.classId)),
      CanonicalJson.e('fields', CanonicalJson.arr(fieldJsons)),
      CanonicalJson.e('constructionEntry', semanticIdJson(this.constructionEntry))
    ]);
  }
}

export class ExternalModuleInterface {
  readonly moduleId: ModuleId;
  readonly kind: ExternalModuleKind;
  readonly imports: ResolvedImport[];
  readonly exports: ExportInterface[];
  readonly classes: ClassInterface[];
  readonly initialization: InitializationMode;

  constructor(moduleId: ModuleId, kind: ExternalModuleKind, imports: ResolvedImport[],
              exports: ExportInterface[], classes: ClassInterface[],
              initialization: InitializationMode) {
    if (moduleId === null) {
      throw new Error('moduleId must not be null');
    }
    if (kind === null) {
      throw new Error('kind must not be null');
    }
    if (initialization === null) {
      throw new Error('initialization must not be null');
    }
    this.moduleId = moduleId;
    this.kind = kind;
    this.imports = imports.slice();
    this.exports = exports.slice();
    this.classes = classes.slice();
    this.initialization = initialization;
  }

  toCanonicalJson(): CanonicalValue {
    const importJsons: CanonicalValue[] = [];
    for (let i = 0; i < this.imports.length; i++) {
      importJsons.push(this.imports[i].toCanonicalJson());
    }
    const exportJsons: CanonicalValue[] = [];
    for (let i = 0; i < this.exports.length; i++) {
      exportJsons.push(this.exports[i].toCanonicalJson());
    }
    const classJsons: CanonicalValue[] = [];
    for (let i = 0; i < this.classes.length; i++) {
      classJsons.push(this.classes[i].toCanonicalJson());
    }
    return CanonicalJson.obj([
      CanonicalJson.e('moduleId', semanticIdJson(this.moduleId)),
      CanonicalJson.e('kind', CanonicalJson.str(this.kind.name)),
      CanonicalJson.e('imports', CanonicalJson.arr(importJsons)),
      CanonicalJson.e('exports', CanonicalJson.arr(exportJsons)),
      CanonicalJson.e('classes', CanonicalJson.arr(classJsons)),
      CanonicalJson.e('initialization', CanonicalJson.str(this.initialization.name))
    ]);
  }
}

export class ProjectInterfaceIndex {
  static readonly FORMAT_VERSION: string = 'deal.semantic-interface/1';

  readonly formatVersion: string;
  readonly modules: Map<ModuleId, ExternalModuleInterface>;

  constructor(formatVersion: string, modules: Map<ModuleId, ExternalModuleInterface>) {
    if (formatVersion === null) {
      throw new Error('formatVersion must not be null');
    }
    if (formatVersion !== ProjectInterfaceIndex.FORMAT_VERSION) {
      throw new Error('formatVersion must be "' + ProjectInterfaceIndex.FORMAT_VERSION
        + '", got "' + formatVersion + '"');
    }
    if (modules === null) {
      throw new Error('modules must not be null');
    }
    this.formatVersion = formatVersion;
    this.modules = new Map<ModuleId, ExternalModuleInterface>(modules);
  }

  toCanonicalJson(): CanonicalValue {
    const entries: CanonicalValue[] = [];
    this.modules.forEach((value: ExternalModuleInterface, key: ModuleId) => {
      if (key.path !== value.moduleId.path) {
        throw new Error('the interface index key ' + key
          + ' does not match the entry\'s moduleId '
          + value.moduleId + ' (a producer defect)');
      }
      entries.push(value.toCanonicalJson());
    });
    return CanonicalJson.obj([
      CanonicalJson.e('formatVersion', CanonicalJson.str(this.formatVersion)),
      CanonicalJson.e('modules', CanonicalJson.arr(entries))
    ]);
  }

  interfaceIndexDigest(): string {
    return CanonicalJson.sha256Hex(CanonicalJson.serializeBytes(this.toCanonicalJson()));
  }
}


