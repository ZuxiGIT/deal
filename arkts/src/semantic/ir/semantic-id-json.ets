// Semantic id canonical JSON projection (the subset of
// ContractSnapshotCanonicalizer used by the interface records).

import { ClassFactoryId, ClassId, FunctionId, ModuleId } from './ids';
import { CanonicalInt, CanonicalJson, CanonicalObj, CanonicalValue } from './canonical-json';

export function semanticIdJson(id: Object): CanonicalValue {
  if (id === null) {
    throw new Error('id must not be null');
  }
  if (id instanceof ModuleId) {
    const m = id as ModuleId;
    return CanonicalJson.obj([
      CanonicalJson.e('path', CanonicalJson.str(m.path)),
      CanonicalJson.e('type', CanonicalJson.str('module'))
    ]);
  }
  if (id instanceof ClassId) {
    const c = id as ClassId;
    return CanonicalJson.obj([
      CanonicalJson.e('modulePath', CanonicalJson.str(c.modulePath)),
      CanonicalJson.e('name', CanonicalJson.str(c.name)),
      CanonicalJson.e('type', CanonicalJson.str('class'))
    ]);
  }
  if (id instanceof FunctionId) {
    const f = id as FunctionId;
    return CanonicalJson.obj([
      CanonicalJson.e('id', idValue(f.id, 'FunctionId')),
      CanonicalJson.e('type', CanonicalJson.str('function'))
    ]);
  }
  if (id instanceof ClassFactoryId) {
    const f = id as ClassFactoryId;
    return CanonicalJson.obj([
      CanonicalJson.e('id', idValue(f.id, 'ClassFactoryId')),
      CanonicalJson.e('type', CanonicalJson.str('classFactory'))
    ]);
  }
  throw new Error('unexpected semantic id shape');
}

export function idValue(v: number, kind: string): CanonicalInt {
  if (v < 0) {
    throw new Error(kind + ' id must be >= 0, got ' + v);
  }
  return CanonicalJson.intValue(v);
}
