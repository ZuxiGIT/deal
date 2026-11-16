// ArkTS DEAL compiler — js backend parity milestone.
//
// Entry mirrors the reference JVM compiler's deal.Main contract for the js
// backend: compileMain(argv) reproduces the argument parsing and exit codes
// (0 success, 1 compile diagnostics, 2 internal error). The Ark runtime
// caller passes argv in explicitly; nothing here touches Node globals.

import { CompileOptions, emptyCompileOptions } from './options';
import { compile } from './compiler';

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

export function compileMain(argv: string[]): number {
  if (argv.length === 0) {
    console.error('usage: compile <entry> [--output <dir>] [--backend js] [--diagnostics-json <path>]');
    return 1;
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
