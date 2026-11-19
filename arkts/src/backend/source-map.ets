// Source-map machinery — port of deal.codegen.SourceMapGenerator and
// deal.codegen.SourceMapRecorder: one version-1 sidecar JSON document per
// module, byte-identical to the JVM's serialization.

import { ModuleId } from '../semantic/ir/ids';

export class SourceMapping {
  readonly generatedLine: number;
  readonly generatedColumn: number;
  readonly sourceLine: number;
  readonly sourceColumn: number;

  constructor(generatedLine: number, generatedColumn: number, sourceLine: number,
              sourceColumn: number) {
    if (generatedLine < 1) {
      throw new Error('generatedLine must be >= 1, got ' + generatedLine);
    }
    if (generatedColumn < 1) {
      throw new Error('generatedColumn must be >= 1, got ' + generatedColumn);
    }
    if (sourceLine < 1) {
      throw new Error('sourceLine must be >= 1, got ' + sourceLine);
    }
    if (sourceColumn < 1) {
      throw new Error('sourceColumn must be >= 1, got ' + sourceColumn);
    }
    this.generatedLine = generatedLine;
    this.generatedColumn = generatedColumn;
    this.sourceLine = sourceLine;
    this.sourceColumn = sourceColumn;
  }
}

export class SourceMapGenerator {
  private readonly entries: SourceMapping[] = [];

  emitStatement(generatedLine: number, generatedColumn: number,
                sourceLine: number, sourceColumn: number): void {
    this.entries.push(new SourceMapping(generatedLine, generatedColumn,
      sourceLine, sourceColumn));
  }

  mappings(): SourceMapping[] {
    return this.entries.slice();
  }

  hasMappings(): boolean {
    return this.entries.length > 0;
  }

  private static jsonEscape(text: string): string {
    let out = '';
    for (let i = 0; i < text.length; i++) {
      const c = text.charAt(i);
      if (c === '"') {
        out += '\\"';
      } else if (c === '\\') {
        out += '\\\\';
      } else if (c === '\n') {
        out += '\\n';
      } else if (c === '\r') {
        out += '\\r';
      } else if (c === '\t') {
        out += '\\t';
      } else if (c.charCodeAt(0) < 0x20) {
        const hex = c.charCodeAt(0).toString(16);
        out += '\\u' + ('0000'.substring(0, 4 - hex.length)) + hex;
      } else {
        out += c;
      }
    }
    return out;
  }

  toJson(sourcePath: string, generatedPath: string): string {
    let sb = '';
    sb += '{\n';
    sb += '  "version": 1,\n';
    sb += '  "source": "' + SourceMapGenerator.jsonEscape(sourcePath) + '",\n';
    sb += '  "generated": "' + SourceMapGenerator.jsonEscape(generatedPath) + '",\n';
    sb += '  "mappings": [\n';
    for (let i = 0; i < this.entries.length; i++) {
      const m = this.entries[i];
      sb += '    { "generatedLine": ' + m.generatedLine
        + ', "generatedColumn": ' + m.generatedColumn
        + ', "sourceLine": ' + m.sourceLine
        + ', "sourceColumn": ' + m.sourceColumn + ' }';
      if (i < this.entries.length - 1) {
        sb += ',';
      }
      sb += '\n';
    }
    sb += '  ]\n';
    sb += '}\n';
    return sb;
  }
}

export class SourceMapRecorder {
  private readonly displaySourceNames = new Map<ModuleId, string>();
  private readonly perModule = new Map<ModuleId, SourceMapGenerator>();

  constructor(displaySourceNames: Map<ModuleId, string>) {
    displaySourceNames.forEach((name: string, module: ModuleId) => {
      this.displaySourceNames.set(module, name);
    });
  }

  displayName(module: ModuleId, fallbackSourceId: string): string {
    const display = module === null ? undefined : this.displaySourceNames.get(module);
    return display !== undefined ? display : fallbackSourceId;
  }

  record(module: ModuleId, generatedLine: number, generatedColumn: number,
         sourceLine: number, sourceColumn: number): void {
    let generator = this.perModule.get(module);
    if (generator === undefined) {
      generator = new SourceMapGenerator();
      this.perModule.set(module, generator);
    }
    generator.emitStatement(generatedLine, generatedColumn, sourceLine, sourceColumn);
  }

  generatorFor(module: ModuleId): SourceMapGenerator | null {
    const generator = this.perModule.get(module);
    return generator === undefined ? null : generator;
  }

  isEmpty(): boolean {
    return this.perModule.size === 0;
  }
}

// Port of deal.codegen.SourceMapPaths: the project-relative display pair of
// one sidecar. The project root is inferred as outputRoot/../.. when the
// relativization stays inside the project; otherwise each path keeps its
// fallback spelling.
export class SourceMapPaths {
  static projectRootOf(outputRoot: string): string {
    return SourceMapPaths.parentOf(SourceMapPaths.parentOf(SourceMapPaths.normalize(outputRoot)));
  }

  private static projectRoot(outputRoot: string): string {
    return SourceMapPaths.projectRootOf(outputRoot);
  }

  static relativeOf(fromDir: string, toPath: string): string {
    return SourceMapPaths.relative(fromDir, toPath);
  }

  static dirnameOf(path: string): string {
    return SourceMapPaths.parentOf(path);
  }

  static basenameOf(path: string): string {
    const trimmed = path.length > 0 && path.endsWith('/')
      ? path.substring(0, path.length - 1) : path;
    const idx = trimmed.lastIndexOf('/');
    return idx < 0 ? trimmed : trimmed.substring(idx + 1);
  }

  private static parentOf(path: string): string {
    const trimmed = path.length > 0 && path.endsWith('/') ? path.substring(0, path.length - 1) : path;
    const idx = trimmed.lastIndexOf('/');
    if (idx < 0) {
      return '';
    }
    return trimmed.substring(0, idx);
  }

  private static normalize(path: string): string {
    return path;
  }

  static sourceDisplay(sourcePath: string, outputRoot: string): string {
    const root = SourceMapPaths.projectRoot(outputRoot);
    const rel = SourceMapPaths.relative(root, sourcePath);
    if (!rel.startsWith('..')) {
      return rel;
    }
    return sourcePath;
  }

  static generatedDisplay(outputRoot: string, generatedPath: string): string {
    const fallback = SourceMapPaths.relative(outputRoot, generatedPath);
    const rel = SourceMapPaths.relative(SourceMapPaths.projectRoot(outputRoot), generatedPath);
    if (!rel.startsWith('..')) {
      return rel;
    }
    return fallback;
  }

  private static relative(fromDir: string, toPath: string): string {
    const fromParts = fromDir.split('/').filter((p: string) => p.length > 0);
    const toParts = toPath.split('/').filter((p: string) => p.length > 0);
    let i = 0;
    while (i < fromParts.length && i < toParts.length && fromParts[i] === toParts[i]) {
      i++;
    }
    let out = '';
    for (let j = i; j < fromParts.length; j++) {
      out += '../';
    }
    for (let j = i; j < toParts.length; j++) {
      out += toParts[j];
      if (j < toParts.length - 1) {
        out += '/';
      }
    }
    if (out.length === 0) {
      return '';
    }
    return out;
  }
}
