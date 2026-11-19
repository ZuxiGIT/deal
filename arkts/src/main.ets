// ArkTS DEAL compiler — js backend parity milestone.
//
// Entry mirrors the reference JVM compiler's deal.Main contract for the js
// backend: compileMain(argv) reproduces the argument parsing and exit codes
// (0 success, 1 compile diagnostics, 2 internal error). The Ark runtime
// caller passes argv in explicitly; nothing here touches Node globals.

import { CompileOptions, emptyCompileOptions } from './options';
import { compile, lexDump, parseDump, checkDump, checkSourceJson } from './compiler';
import { compileProjectSource, compileProjectJson } from './project/compile';
import { generateUiDump } from './dealui/generate-ui';

export function parseArgs(argv: string[]): CompileOptions {
  const options = emptyCompileOptions();
  let entrySeen = false;
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '--output' || arg === '-o') {
      if (i + 1 >= argv.length) {
        throw new Error('deal: --output requires a directory argument');
      }
      options.outputDir = argv[i + 1];
      i++;
    } else if (arg === '--backend') {
      if (i + 1 >= argv.length) {
        throw new Error('deal: --backend requires a backend name');
      }
      options.backendName = argv[i + 1];
      i++;
    } else if (arg === '--diagnostics-json') {
      if (i + 1 >= argv.length) {
        throw new Error('deal: --diagnostics-json requires a path argument');
      }
      options.diagnosticsJsonPath = argv[i + 1];
      i++;
    } else if (arg === '--verbose' || arg === '-v') {
      options.verbose = true;
    } else {
      if (arg.startsWith('-')) {
        throw new Error('deal: unknown option ' + arg);
      }
      if (entrySeen) {
        throw new Error('deal: multiple entry files specified');
      }
      options.entryPath = arg;
      entrySeen = true;
    }
  }
  if (!entrySeen) {
    throw new Error('deal: missing entry file');
  }
  return options;
}

// Runs one dump command and returns the output text (no printing): the
// device runner app calls this and writes the result to its sandbox.
export function runCommand(argv: string[]): string {
  if (argv[0] === 'lex') {
    if (argv.length < 3) {
      throw new Error('usage: lex <file> <source>');
    }
    return lexDump(argv[2], argv[1]);
  }
  if (argv[0] === 'parse') {
    if (argv.length < 3) {
      throw new Error('usage: parse <file> <source>');
    }
    return parseDump(argv[2], argv[1]);
  }
  if (argv[0] === 'check') {
    if (argv.length < 3) {
      throw new Error('usage: check <file> <source>');
    }
    return checkDump(argv[2], argv[1]);
  }
  if (argv[0] === 'check-json') {
    if (argv.length < 3) {
      throw new Error('usage: check-json <file> <source> [hostDeclsJson]');
    }
    return checkSourceJson(argv[2], argv[1],
      argv.length > 4 ? argv[4] : undefined);
  }
  if (argv[0] === 'compile-js') {
    if (argv.length < 3) {
      throw new Error('usage: compile-js <file> <source> [root]');
    }
    const root = argv.length > 3 ? argv[3] : '';
    const result = compileProjectSource(argv[2], argv[1], root);
    if (result.emission === null) {
      if (result.diagnostics.length > 0) {
        return '==DIAG==\n' + result.diagnosticsJson;
      }
      return 'ERROR: compile failed: ' + result.message;
    }
    return result.emission.modules[0].source
      + '\n==MAP==\n' + result.sourceMapJson;
  }
  if (argv[0] === 'compile-project') {
    if (argv.length < 3) {
      throw new Error('usage: compile-project <name> <projectJson>');
    }
    return compileProjectJson(argv[2]);
  }
  if (argv[0] === 'compile-project-status') {
    if (argv.length < 3) {
      throw new Error('usage: compile-project-status <name> <projectJson>');
    }
    const doc = compileProjectJson(argv[2]);
    let status = doc;
    try {
      const parsed = JSON.parse(doc) as Record<string, Object>;
      const modules = parsed['modules'];
      status = JSON.stringify({
        internalError: parsed['internalError'],
        diagnostics: parsed['diagnostics'],
        moduleCount: Array.isArray(modules) ? modules.length : null
      });
    } catch (error) {
      status = JSON.stringify({ internalError: 'malformed result', diagnostics: null,
        moduleCount: null });
    }
    return status;
  }
  if (argv[0] === 'generate-ui') {
    if (argv.length < 3) {
      throw new Error('usage: generate-ui <name> <projectJson>');
    }
    const descriptor = JSON.parse(argv[2]) as UiDescriptor;
    const framework = new Map<string, string>();
    const fwKeys = Object.keys(descriptor.framework);
    for (let i = 0; i < fwKeys.length; i++) {
      framework.set(fwKeys[i], descriptor.framework[fwKeys[i]]);
    }
    return generateUiDump(descriptor.viewPath, descriptor.viewSource,
      descriptor.dealPath, descriptor.dealSource, descriptor.packSpecifier,
      descriptor.packSource, framework);
  }
  throw new Error('deal: unsupported command ' + argv[0]);
}

export function compileMain(argv: string[]): number {
  if (argv.length === 0) {
    console.error('usage: compile <entry> [--output <dir>] [--backend js] [--diagnostics-json <path>]');
    console.error('       lex <file> <source>');
    return 1;
  }
  if (argv[0] === 'lex' || argv[0] === 'parse' || argv[0] === 'check') {
    try {
      console.log(runCommand(argv));
      return 0;
    } catch (error) {
      console.error(error.message);
      return 1;
    }
  }
  if (argv[0] !== 'compile') {
    console.error('deal: unknown command ' + argv[0]);
    return 1;
  }
  let options: CompileOptions;
  try {
    options = parseArgs(argv.slice(1));
  } catch (error) {
    console.error(error.message);
    return 1;
  }
  try {
    return compile(options);
  } catch (error) {
    console.error('deal: internal error: ' + error.message);
    return 2;
  }
}

// Ark runtime CLI entrypoint: the ark VM passes the command-line arguments
// after '--' as a FixedArray<string>.
export function main(argv: string[]): void {
  compileMain(argv);
}

class UiDescriptor {
  viewPath: string = '';
  viewSource: string = '';
  dealPath: string = '';
  dealSource: string = '';
  packSpecifier: string = '';
  packSource: string = '';
  framework: Record<string, string> = {};
}
