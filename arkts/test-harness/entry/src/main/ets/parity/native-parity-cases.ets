export const NATIVE_PARITY_DEFAULT_ROOT: string = '/native/parity';
export const NATIVE_PARITY_SUITE_VERSION: string = '1';

export class NativeParityCase {
  readonly id: string;
  readonly command: string;
  readonly accepted: boolean;
  readonly inputJson: string;

  constructor(id: string, command: string, accepted: boolean, inputJson: string) {
    this.id = id;
    this.command = command;
    this.accepted = accepted;
    this.inputJson = inputJson;
  }
}

export class NativeParityRecord {
  readonly id: string;
  readonly command: string;
  readonly report: string;

  constructor(id: string, command: string, report: string) {
    this.id = id;
    this.command = command;
    this.report = report;
  }
}

class ParityModule {
  readonly id: string;
  readonly source: string;

  constructor(id: string, source: string) {
    this.id = id;
    this.source = source;
  }
}

class ParityExternal {
  readonly specifier: string;
  readonly source: string;

  constructor(specifier: string, source: string) {
    this.specifier = specifier;
    this.source = source;
  }
}

class ParityImport {
  readonly importer: string;
  readonly specifier: string;
  readonly target: string;

  constructor(importer: string, specifier: string, target: string) {
    this.importer = importer;
    this.specifier = specifier;
    this.target = target;
  }
}

class ParityDefinition {
  readonly id: string;
  readonly accepted: boolean;
  readonly modules: ParityModule[];
  readonly externals: ParityExternal[];
  readonly imports: ParityImport[];

  constructor(id: string, accepted: boolean, modules: ParityModule[],
              externals: ParityExternal[], imports: ParityImport[]) {
    this.id = id;
    this.accepted = accepted;
    this.modules = modules;
    this.externals = externals;
    this.imports = imports;
  }
}

function moduleOf(id: string, source: string): ParityModule {
  return new ParityModule(id, source);
}

function externalOf(specifier: string, source: string): ParityExternal {
  return new ParityExternal(specifier, source);
}

function importOf(importer: string, specifier: string, target: string): ParityImport {
  return new ParityImport(importer, specifier, target);
}

function definitionOf(id: string, accepted: boolean, modules: ParityModule[],
                      externals: ParityExternal[], imports: ParityImport[]): ParityDefinition {
  return new ParityDefinition(id, accepted, modules, externals, imports);
}

function modulePath(moduleId: string): string {
  return moduleId.split('.').join('/');
}

function sourceFile(root: string, moduleId: string): string {
  return root + '/src/' + modulePath(moduleId) + '.deal';
}

function externalSourceFile(root: string, specifier: string): string {
  return root + '/bindings/' + specifier.split('/').join('-') + '.d.deal';
}

function quoted(value: string): string {
  return JSON.stringify(value);
}

function descriptorJson(root: string, definition: ParityDefinition): string {
  let modules = '{';
  for (let i = 0; i < definition.modules.length; i++) {
    const module = definition.modules[i];
    if (i > 0) {
      modules += ',';
    }
    modules += quoted(module.id) + ':' + quoted(module.source);
  }
  modules += '}';

  let sourceFiles = '{';
  for (let i = 0; i < definition.modules.length; i++) {
    const module = definition.modules[i];
    if (i > 0) {
      sourceFiles += ',';
    }
    sourceFiles += quoted(module.id) + ':' + quoted(sourceFile(root, module.id));
  }
  sourceFiles += '}';

  let externals = '{';
  let externalSources = '{';
  for (let i = 0; i < definition.externals.length; i++) {
    const external = definition.externals[i];
    if (i > 0) {
      externals += ',';
      externalSources += ',';
    }
    externals += quoted(external.specifier) + ':' + quoted(external.source);
    externalSources += quoted(external.specifier) + ':'
      + quoted(externalSourceFile(root, external.specifier));
  }
  externals += '}';
  externalSources += '}';

  let resolvedImports = '{';
  for (let i = 0; i < definition.modules.length; i++) {
    const module = definition.modules[i];
    if (i > 0) {
      resolvedImports += ',';
    }
    resolvedImports += quoted(module.id) + ':{';
    let first = true;
    for (let j = 0; j < definition.imports.length; j++) {
      const edge = definition.imports[j];
      if (edge.importer !== module.id) {
        continue;
      }
      if (!first) {
        resolvedImports += ',';
      }
      first = false;
      resolvedImports += quoted(edge.specifier) + ':' + quoted(edge.target);
    }
    resolvedImports += '}';
  }
  resolvedImports += '}';

  let identityRoots = '{';
  for (let i = 0; i < definition.modules.length; i++) {
    const module = definition.modules[i];
    if (i > 0) {
      identityRoots += ',';
    }
    identityRoots += quoted(module.id) + ':{"configuredText":"src","normalizedPath":'
      + quoted(root + '/src') + '}';
  }
  identityRoots += '}';

  let checkOrder = '[';
  for (let i = 0; i < definition.modules.length; i++) {
    if (i > 0) {
      checkOrder += ',';
    }
    checkOrder += quoted(definition.modules[i].id);
  }
  checkOrder += ']';

  return '{"languageVersion":"1.6","projectRoot":' + quoted(root)
    + ',"entryModule":"main","moduleRootText":"src","outputRoot":'
    + quoted(root + '/out') + ',"modules":' + modules
    + ',"sourceFiles":' + sourceFiles + ',"externals":' + externals
    + ',"externalSourceFiles":' + externalSources
    + ',"resolvedImportTargets":' + resolvedImports
    + ',"moduleIdentityRoots":' + identityRoots
    + ',"moduleCheckOrder":' + checkOrder + '}';
}

const DEFINITIONS: ParityDefinition[] = [
  definitionOf('accepted-console-string-number', true, [
    moduleOf('main', 'export function main(): void {\n'
      + '  console.log(String(Number("41") + 1));\n'
      + '  console.log(String(Number("")));\n'
      + '  console.log(String(Number("0x10")));\n'
      + '}\n')
  ], [], []),
  definitionOf('accepted-unicode-computed-record', true, [
    moduleOf('main', 'export function main(): void {\n'
      + '  const key: string = "😀";\n'
      + '  const record: Record<string, unknown> = { ["😀"]: "café", [key]: "✓ 𝄞" };\n'
      + '  record[key] = "updated";\n'
      + '  delete record[key];\n'
      + '  console.log("ok");\n'
      + '}\n')
  ], [], []),
  definitionOf('accepted-const-conditional-update-array', true, [
    moduleOf('main', 'function classify(value: number): string {\n'
      + '  const floor: number = Math.floor(value);\n'
      + '  if (Number.isNaN(value)) { return "nan"; }\n'
      + '  return floor >= 10 ? "large" : "small";\n'
      + '}\n\n'
      + 'export function main(): void {\n'
      + '  const values: number[] = [];\n'
      + '  let index: number = 0;\n'
      + '  values.push(3.7);\n'
      + '  values.push(10.2);\n'
      + '  index++;\n'
      + '  console.log(classify(values[index]));\n'
      + '}\n')
  ], [], []),
  definitionOf('accepted-capturing-typed-arrow', true, [
    moduleOf('main', 'export function main(): void {\n'
      + '  let value: number = 2;\n'
      + '  const add: (x: number) => number = (x: number): number => x + value;\n'
      + '  value = 5;\n'
      + '  console.log(String(add(3)));\n'
      + '}\n')
  ], [], []),
  definitionOf('accepted-multi-module-host-declaration', true, [
    moduleOf('helper', 'export function scale(value: number): number {\n'
      + '  return value * 2;\n'
      + '}\n'),
    moduleOf('main', 'import * as helper from "./helper";\n'
      + 'import * as host from "host.math";\n\n'
      + 'export function main(): void {\n'
      + '  const base: number = helper.scale(3);\n'
      + '  console.log(String(host.floorTwice(base)));\n'
      + '}\n')
  ], [
    externalOf('host.math', 'export function floorTwice(value: number): number;\n')
  ], [
    importOf('main', './helper', 'helper')
  ]),
  definitionOf('accepted-template-escape-decoding', true, [
    moduleOf('main', 'export function main(): void {\n'
      + '  const n: number = 7;\n'
      + '  console.log(`a\\tb\\nc\\rd\\be\\ff\\vg\\0h`);\n'
      + '  console.log(`one\r\ntwo\rthree`);\n'
      + '  console.log(`a\\`b\\${c}`);\n'
      + '  console.log(`one\\\ntwo\\\r\nthree`);\n'
      + '  console.log(`\\x41\\u0042\\u{1F600}`);\n'
      + '  console.log(`outer ${`inner\\t${n}`} tail`);\n'
      + '}\n')
  ], [], []),
  definitionOf('accepted-identifier-shorthand', true, [
    moduleOf('main', 'export function main(): void {\n'
      + '  const value: number = 1;\n'
      + '  const async: number = 2;\n'
      + '  const as: number = 3;\n'
      + '  const from: number = 4;\n'
      + '  const of: number = 5;\n'
      + '  const record: Record<string, unknown> = { value, async, as, from, of };\n'
      + '}\n')
  ], [], []),
  definitionOf('rejected-reserved-shorthand', false, [
    moduleOf('main', 'export function main(): void {\n'
      + '  const record: Record<string, unknown> = { return };\n'
      + '}\n')
  ], [], []),
  definitionOf('rejected-type', false, [
    moduleOf('main', 'export function main(): void {\n'
      + '  console.log(String(true));\n'
      + '}\n')
  ], [], []),
  definitionOf('rejected-arity', false, [
    moduleOf('main', 'function add(a: number, b: number): number {\n'
      + '  return a + b;\n'
      + '}\n\n'
      + 'export function main(): void {\n'
      + '  console.log(String(add(1)));\n'
      + '}\n')
  ], [], []),
  definitionOf('rejected-await', false, [
    moduleOf('main', 'async function value(): Promise<number> { return 5; }\n\n'
      + 'export function main(): void {\n'
      + '  const result: number = await value();\n'
      + '  console.log(String(result));\n'
      + '}\n')
  ], [], [])
];

export function nativeParityCasesAt(baseRoot: string): NativeParityCase[] {
  const cases: NativeParityCase[] = [];
  for (let i = 0; i < DEFINITIONS.length; i++) {
    const definition = DEFINITIONS[i];
    const root = baseRoot + '/' + definition.id;
    cases.push(new NativeParityCase(definition.id, 'compile-project',
      definition.accepted, descriptorJson(root, definition)));
  }
  return cases;
}

export function nativeParityCases(): NativeParityCase[] {
  return nativeParityCasesAt(NATIVE_PARITY_DEFAULT_ROOT);
}

export function chunkUtf16(text: string, limit: number): string[] {
  const chunks: string[] = [];
  let start = 0;
  while (start < text.length) {
    let end = Math.min(start + limit, text.length);
    if (end < text.length && end > start) {
      const last = text.charCodeAt(end - 1);
      if (last >= 0xD800 && last <= 0xDBFF) {
        end = end + 1;
      }
    }
    chunks.push(text.substring(start, end));
    start = end;
  }
  return chunks;
}

export function serializeNativeParityRecord(record: NativeParityRecord): string {
  return '{"id":' + quoted(record.id) + ',"command":' + quoted(record.command)
    + ',"report":' + quoted(record.report) + '}';
}
