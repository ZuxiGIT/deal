import { ClassDeclaration, ExportDeclaration, ImportDeclaration, ProgramNode } from '../ast/nodes';
import { CanonicalJson } from '../semantic/ir/canonical-json';
import { projectUiAnnotation, UiAnnotationType } from './annotation-syntax';

// The JVM digest uses TypeRef's record text, not the resolved descriptor or
// the spelling of an enclosing field (whose absence flag isn't in TypeRef).
function typeRefText(type: UiAnnotationType): string {
  return 'TypeRef[name=' + type.name + ', optional=' + type.optional + ', dimensions=' + type.dimensions
    + ', readonlyLayers=[' + type.readonlyLayers.join(', ') + '], nullableElements=['
    + type.nullableElements.join(', ') + '], undefined=' + type.undefined + ', undefinedElements=['
    + type.undefinedElements.join(', ') + ']]';
}

function sortedMapText(entries: Map<string, string>): string {
  const pairs: string[] = [];
  // Java TreeMap's natural String order also compares UTF-16 code units.
  for (const key of Array.from(entries.keys()).sort()) {
    pairs.push(key + '=' + entries.get(key));
  }
  return '{' + pairs.join(', ') + '}';
}

function aliasPath(importer: string, specifier: string): string {
  if (!specifier.startsWith('.')) return specifier;
  if (!importer.startsWith('/')) {
    throw new Error('Bridge schema requires an absolute application path for relative nominal import: ' + specifier);
  }
  const parent = importer.substring(0, importer.lastIndexOf('/') + 1);
  const parts: string[] = [];
  for (const part of (parent + specifier).split('/')) {
    if (part === '..') {
      parts.pop();
    } else if (part !== '' && part !== '.') {
      parts.push(part);
    }
  }
  const path = '/' + parts.join('/');
  return path.endsWith('.deal') ? path : path + '.deal';
}

// Match UiDealGenerator's digest inputs. Use the same lexical alias rewriting
// as the JVM, without consulting the filesystem or guessing a working directory.
export function bridgeSchemaDigest(app: ProgramNode, rootStateType: string,
                                   declarations: Map<string, string>, packDigests: Map<string, string>): string {
  const imports = new Map<string, string>();
  const aliases = new Map<string, string>();
  for (const statement of app.statements) {
    if (statement instanceof ImportDeclaration) imports.set(statement.alias, statement.modulePath);
  }
  const qualifier = (name: string): string => {
    const specifier = imports.get(name);
    if (specifier === undefined) return name;
    const existing = aliases.get(name);
    if (existing !== undefined) return existing;
    const alias = 'UiModule_' + CanonicalJson.sha256Hex(aliasPath(app.span.file, specifier)).substring(0, 16);
    aliases.set(name, alias);
    return alias;
  };
  const stateSchema: string[] = [rootStateType];
  for (const statement of app.statements) {
    const declaration = statement instanceof ExportDeclaration ? statement.declaration : statement;
    if (!(declaration instanceof ClassDeclaration)) continue;
    stateSchema.push(declaration.name);
    for (const field of declaration.fields) {
      stateSchema.push(field.name + ':' + typeRefText(projectUiAnnotation(field.type, qualifier)));
    }
  }
  return CanonicalJson.sha256Hex(stateSchema.join('|') + sortedMapText(declarations) + sortedMapText(packDigests));
}
