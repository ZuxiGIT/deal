#!/usr/bin/env node
// Host-only parity adapter. This exercises the canonical ArkTS algorithms under
// Node after syntax erasure; native Ark runtime verification is separate.
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');
const { pathToFileURL } = require('node:url');
require('./host-loader.cjs');
const root = path.resolve(__dirname, '..');
const { runCommand } = require('./src/main.ets');
const { compileProjectJson } = require('./src/project/compile.ets');
const { StrictManifestParser } = require('./src/project/manifest.ets');
const { CompilerDiagnostic } = require('./src/diagnostics/compiler-diagnostic.ets');
const { DiagnosticCode } = require('./src/diagnostics/diagnostic-code.ets');
const { DiagnosticRange, RangeOrigin } = require('./src/diagnostics/range.ets');
const {
  DiagnosticFacts, PathKind, PathSegment, ResolutionContext
} = require('./src/diagnostics/diagnostic-facts.ets');
const { DiagnosticTransportV3 } = require('./src/diagnostics/diagnostic-transport-v3.ets');
const { Lexer } = require('./src/lexer/lexer.ets');
const { Parser } = require('./src/parser/parser.ets');
const { ModuleShapeValidator } = require('./src/project/module-shape.ets');
const { ExportDeclaration, ClassDeclaration, ImportDeclaration } = require('./src/ast/nodes.ets');
const read = file => fs.readFileSync(file, 'utf8');
const write = (file, text) => { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text); };
function strictUtf8Decode(bytes) {
  let text = '';
  let i = 0;
  while (i < bytes.length) {
    const lead = bytes[i];
    if (lead <= 0x7f) {
      text += String.fromCharCode(lead);
      i++;
      continue;
    }
    let need;
    let codepoint;
    if (lead >= 0xc2 && lead <= 0xdf) {
      need = 1;
      codepoint = lead & 0x1f;
    } else if (lead >= 0xe0 && lead <= 0xef) {
      need = 2;
      codepoint = lead & 0x0f;
    } else if (lead >= 0xf0 && lead <= 0xf4) {
      need = 3;
      codepoint = lead & 0x07;
    } else {
      return { text: text, malformedOffset: i, malformedLength: 1, malformed: true };
    }
    let consumed = 1;
    for (let k = 1; k <= need; k++) {
      if (i + k >= bytes.length) {
        return { text: text, malformedOffset: i, malformedLength: k, malformed: true };
      }
      const next = bytes[i + k];
      if (next < 0x80 || next > 0xbf) {
        return { text: text, malformedOffset: i, malformedLength: k, malformed: true };
      }
      if (k === 1) {
        if ((lead === 0xe0 && next < 0xa0) || (lead === 0xf0 && next < 0x90)
            || (lead === 0xf4 && next > 0x8f)) {
          return { text: text, malformedOffset: i, malformedLength: 1, malformed: true };
        }
      }
      codepoint = (codepoint << 6) | (next & 0x3f);
      consumed++;
    }
    if (lead === 0xed && codepoint >= 0xd800 && codepoint <= 0xdfff) {
      return { text: text, malformedOffset: i, malformedLength: consumed, malformed: true };
    }
    text += String.fromCodePoint(codepoint);
    i += consumed;
  }
  return { text: text, malformedOffset: -1, malformedLength: 0, malformed: false };
}

function positionAfter(text) {
  let line = 1, column = 1, offset = 0;
  for (let i = 0; i < text.length;) {
    const high = text.charCodeAt(i);
    let units = 1;
    let scalar = high;
    if (high >= 0xd800 && high <= 0xdbff && i + 1 < text.length) {
      const low = text.charCodeAt(i + 1);
      if (low >= 0xdc00 && low <= 0xdfff) {
        units = 2;
        scalar = ((high - 0xd800) << 10) + (low - 0xdc00) + 0x10000;
      }
    }
    if (scalar === 0x0a) {
      if (!(i > 0 && text.charCodeAt(i - 1) === 0x0d)) {
        line++;
        column = 1;
      }
    } else if (scalar === 0x0d) {
      line++;
      column = 1;
    } else {
      column += units;
    }
    i += units;
    offset += units;
  }
  return { line: line, column: column, offset: offset };
}

function decodeFailureJson(manifestPath, decode) {
  const position = positionAfter(decode.text);
  const range = new DiagnosticRange(manifestPath, position.line, position.column,
    position.line, position.column + 1, position.offset, position.offset + 1, 1,
    RangeOrigin.SOURCE);
  const kind = decode.malformed ? 'malformed' : 'unmappable';
  const message = "deal.json '" + manifestPath + "' is not strictly valid UTF-8: "
    + kind + ' byte sequence of length ' + decode.malformedLength
    + ' begins at byte offset ' + decode.malformedOffset
    + ' (a replacement character is never substituted)';
  const diagnostic = CompilerDiagnostic.error(DiagnosticCode.E2010, message, range);
  return DiagnosticTransportV3.toCompilerJson([diagnostic], null, [], false, null);
}

function sourceRange(manifestPath, range) {
  if (range === null || range === undefined) {
    return DiagnosticRange.synthetic(manifestPath);
  }
  return new DiagnosticRange(manifestPath, range.startLine, range.startColumn,
    range.endLine, range.endColumn, range.startScalarOffset, range.endScalarOffset,
    range.endScalarOffset - range.startScalarOffset, RangeOrigin.SOURCE);
}

function locatorFailureJson(manifestPath, source, message, range, reason, pathNames,
                            expected, actual) {
  const guidance = [
    'Inspect the configured member and its resolved path, then explicitly choose the '
      + 'intended distinct root/declaration. No replacement path, import specifier or '
      + 'declaration is inferred; resolution remains fail-fast. '
      + 'See docs/spec-v1.6.md#package-manifest.'
  ];
  const segments = [];
  for (let i = 0; i < pathNames.length; i++) {
    segments.push(new PathSegment(PathKind.FIELD, pathNames[i]));
  }
  const facts = new DiagnosticFacts(reason, 'manifest.resolve', expected, actual,
    guidance, segments);
  const diagnostic = CompilerDiagnostic.error(DiagnosticCode.E2010, message, range)
    .withFacts(facts);
  const sources = new Map();
  sources.set(manifestPath, source);
  return DiagnosticTransportV3.toCompilerJson([diagnostic], sources, [], false, null);
}

function isRegularFile(file) {
  try {
    return fs.statSync(file).isFile();
  } catch (error) {
    return false;
  }
}

function isExistingDirectory(file) {
  try {
    return fs.statSync(file).isDirectory();
  } catch (error) {
    return false;
  }
}

function findManifests(entryReal) {
  const manifests = [];
  let directory = path.dirname(entryReal);
  while (true) {
    const candidate = path.join(directory, 'deal.json');
    if (isRegularFile(candidate)) {
      try {
        manifests.push(fs.realpathSync(candidate));
      } catch (error) {
        // A candidate that cannot be resolved is not a manifest.
      }
    }
    const parent = path.dirname(directory);
    if (parent === directory) {
      return manifests;
    }
    directory = parent;
  }
}

function manifestAmbiguityJson(entry, manifests) {
  const message = "deal: multiple deal.json project manifests found among the"
    + " ancestor directories of entry file ''" + entry
    + "''; exactly one ancestor manifest may govern a project";
  let diagnostic = CompilerDiagnostic.error(DiagnosticCode.E2010, message,
    DiagnosticRange.synthetic(entry)).withNote('missing anchor: ' + entry + ':1:1', null);
  for (const manifest of manifests) {
    diagnostic = diagnostic.withNote('candidate manifest: ' + manifest, null);
  }
  return DiagnosticTransportV3.toCompilerJson([diagnostic], null, [], false, null);
}

function canonicalizeExisting(text) {
  const absolute = path.resolve(text);
  let resolved;
  try {
    resolved = fs.realpathSync(absolute);
  } catch (error) {
    if (error.code === 'ENOENT') {
      return { ok: false, kind: 'NOT_FOUND', reason: 'path does not exist: ' + absolute };
    }
    return { ok: false, kind: 'IO_ERROR', reason: 'cannot resolve ' + absolute + ': ' + error.name
      + (error.message ? ': ' + error.message : '') };
  }
  if (!isRegularFile(resolved)) {
    return { ok: false, kind: 'NOT_REGULAR', reason: 'path does not name a regular file after full symlink '
      + 'resolution: ' + resolved };
  }
  try {
    fs.accessSync(resolved, fs.constants.R_OK);
  } catch (error) {
    return { ok: false, kind: 'NOT_READABLE', reason: 'file is not readable: ' + resolved };
  }
  return { ok: true, path: resolved };
}

function normalizePrefixResolved(text) {
  const absolute = path.resolve(text);
  const parsed = path.parse(absolute);
  const parts = absolute.slice(parsed.root.length).split(path.sep).filter(part => part.length > 0);
  let prefix = parsed.root;
  const suffix = [];
  let stopped = false;
  for (let i = 0; i < parts.length; i++) {
    if (!stopped) {
      const candidate = path.join(prefix, parts[i]);
      if (isExistingDirectory(candidate)) {
        prefix = candidate;
      } else {
        stopped = true;
        suffix.push(parts[i]);
      }
    } else {
      suffix.push(parts[i]);
    }
  }
  let resolved;
  try {
    resolved = fs.realpathSync(prefix);
  } catch (error) {
    return { ok: false, reason: 'cannot resolve existing directory prefix ' + prefix
      + ': ' + error.name + (error.message ? ': ' + error.message : '') };
  }
  return { ok: true, path: path.join(resolved, ...suffix) };
}

function joinPathText(base, relative) {
  return base.length === 0 || base.endsWith('/') ? base + relative : base + '/' + relative;
}

function lengthPrefixedUtf8(value) {
  const bytes = Buffer.from(value, 'utf8');
  const prefix = Buffer.alloc(8);
  let length = bytes.length;
  for (let i = 7; i >= 0; i--) {
    prefix[i] = length & 0xff;
    length = Math.floor(length / 256);
  }
  return Buffer.concat([prefix, bytes]);
}

function sha256Hex(bytes) {
  return crypto.createHash('sha256').update(bytes).digest('hex');
}

function deploymentModuleId(manifestBytes, canonicalUri) {
  const digest = sha256Hex(manifestBytes);
  const hash = sha256Hex(Buffer.concat([
    lengthPrefixedUtf8(digest),
    lengthPrefixedUtf8(canonicalUri),
  ]));
  return 'm' + hash.slice(0, 16);
}

function unclassifiedClassGateJson(entryPath, source, projectRoot) {
  const lexed = new Lexer(source, entryPath, false, true).tokenize();
  const parsed = new Parser(lexed.tokens, entryPath, lexed.directiveEvents, true).parse();
  if (lexed.diagnostics.length > 0 || parsed.diagnostics.length > 0) {
    return null;
  }
  const diagnostics = [];
  for (let i = 0; i < parsed.program.statements.length; i++) {
    const statement = parsed.program.statements[i];
    const declaration = statement instanceof ExportDeclaration
      ? statement.declaration : statement;
    if (!(declaration instanceof ClassDeclaration)) {
      continue;
    }
    diagnostics.push(CompilerDiagnostic.error(DiagnosticCode.E2010,
      "Class '" + declaration.name + "' cannot be represented: the declaring module"
        + ' has no public module identity (an out-of-root relative source,'
        + ' a rooted non-externals .d.deal declaration)',
      declaration.span.range()));
  }
  if (diagnostics.length === 0) {
    return null;
  }
  const sources = new Map();
  sources.set(entryPath, source);
  return DiagnosticTransportV3.toCompilerJson(diagnostics, sources, [], false,
    projectRoot);
}

function importDiagnostic(code, statement, relative, attempted, reason, expected, actual, message) {
  const mode = relative ? 'relative' : 'bare';
  const guidance = relative
    ? 'Inspect the specifier relative to the importer directory; relative imports do not search configured module roots.'
    : 'Inspect configured module roots, authoritative externals; bare imports do not fall back to the importer directory or working directory.';
  const facts = new DiagnosticFacts(reason, 'module.resolve', expected, actual, [guidance])
    .withResolution(new ResolutionContext(statement.modulePath, mode, attempted.slice(0, 32),
      attempted.length, attempted.length > 32));
  return CompilerDiagnostic.error(code, message, statement.span.range())
    .withFacts(facts);
}

function discoverImport(statement, importer, roots, externals) {
  const specifier = statement.modulePath;
  const relative = specifier.startsWith('./') || specifier.startsWith('../');
  if (!relative && Object.hasOwn(externals, specifier)) {
    return externals[specifier];
  }
  const directories = relative ? [path.dirname(importer)] : roots;
  const attempted = [];
  for (const directory of directories) {
    const base = path.resolve(directory, specifier);
    for (const candidate of [base + '.deal', path.join(base, 'index.deal'),
      base + '.d.deal', path.join(base, 'index.d.deal')]) {
      attempted.push(candidate);
      if (!fs.existsSync(candidate)) {
        continue;
      }
      const converted = canonicalizeExisting(candidate);
      if (converted.ok) {
        if (!relative && converted.path.endsWith('.d.deal')
            && !Object.values(externals).includes(converted.path)) {
          return importDiagnostic(DiagnosticCode.E2009, statement, relative, attempted,
            'module.external-undeclared', 'declaration registered in deal.json externals',
            'unregistered declaration', "Import of external host module '" + specifier
            + "' is not declared in deal.json externals (resolved declaration file: '"
            + converted.path + "')");
        }
        return candidate;
      }
      return importDiagnostic(DiagnosticCode.E2003, statement, relative, attempted, 'module.candidate-unreadable',
        'readable regular module file', converted.kind,
        "Module not found: '" + specifier + "'. Candidate '" + candidate
        + "' is not a readable module: " + converted.reason);
    }
  }
  return importDiagnostic(DiagnosticCode.E2003, statement, relative, attempted, 'module.search-exhausted',
    'readable module candidate', 'no candidate found',
    "Module not found: '" + specifier + "'. Attempted: " + attempted.join(', '));
}

function discoveryFailureJson(entry, roots, externals, projectRoot) {
  const pending = [entry];
  const visited = new Set();
  const sources = new Map();
  const diagnostics = [];
  let failedResolution = false;
  for (let index = 0; index < pending.length; index++) {
    const file = pending[index];
    if (visited.has(file)) {
      continue;
    }
    visited.add(file);
    const source = read(file);
    sources.set(file, source);
    const lexed = new Lexer(source, file, false, true).tokenize();
    diagnostics.push(...lexed.diagnostics);
    if (lexed.diagnostics.some(diagnostic => diagnostic.severity === 'error')) {
      continue;
    }
    const parsed = new Parser(lexed.tokens, file, lexed.directiveEvents, true).parse();
    diagnostics.push(...parsed.diagnostics,
      ...ModuleShapeValidator.validate(parsed.program, file.endsWith('.d.deal')));
    for (const statement of parsed.program.statements) {
      if (!(statement instanceof ImportDeclaration)) {
        continue;
      }
      const resolved = discoverImport(statement, file, roots, externals);
      if (typeof resolved === 'string') {
        pending.push(resolved);
      } else {
        failedResolution = true;
        diagnostics.push(resolved);
      }
    }
  }
  return failedResolution
    ? DiagnosticTransportV3.toCompilerJson(diagnostics, sources, [], false, projectRoot)
    : null;
}

function projectInput(entryArgument, output) {
  const entry = path.resolve(entryArgument);
  let entryReal = entry;
  try {
    entryReal = fs.realpathSync(entry);
  } catch (error) {
  }
  const manifests = findManifests(entryReal);
  if (manifests.length > 1) {
    return { diagnosticsJson: manifestAmbiguityJson(entryArgument, manifests) };
  }
  const manifestPath = manifests[0] ?? null;
  let manifest;
  let manifestSource = null;
  let manifestBytes = null;
  let directory;
  if (manifestPath === null) {
    directory = path.dirname(entryReal);
    manifest = {
      languageVersion: '1.6',
      moduleRoots: [{ value: '.', sourceRange: null }],
      externals: new Map()
    };
  } else {
    directory = path.dirname(manifestPath);
    const bytes = fs.readFileSync(manifestPath);
    manifestBytes = bytes;
    const decoded = strictUtf8Decode(bytes);
    if (decoded.malformedOffset >= 0) {
      return { diagnosticsJson: decodeFailureJson(manifestPath, decoded) };
    }
    manifestSource = decoded.text;
    const admission = StrictManifestParser.parse(manifestPath, manifestSource);
    if (admission.failure) {
      return { diagnosticsJson: admission.toCompilerJson(false) };
    }
    manifest = admission.manifest;
  }
  const configuredRoots = manifestPath === null
    ? [{ value: '.', sourceRange: null }] : manifest.moduleRoots;
  const convertedRoots = [];
  const seenRoots = new Map();
  for (let i = 0; i < configuredRoots.length; i++) {
    const root = configuredRoots[i];
    const converted = normalizePrefixResolved(joinPathText(directory, root.value));
    if (!converted.ok) {
      const range = sourceRange(manifestPath === null ? entryReal : manifestPath,
        root.sourceRange);
      return { diagnosticsJson: locatorFailureJson(
        manifestPath === null ? entryReal : manifestPath, manifestSource || '',
        "deal.json: 'moduleRoots' entry '" + root.value + "' cannot be converted: "
          + converted.reason, range, 'config.root-conversion', ['moduleRoots'],
        'convertible relative root path', root.value) };
    }
    const first = seenRoots.get(converted.path);
    if (first !== undefined) {
      const range = sourceRange(manifestPath, root.sourceRange);
      return { diagnosticsJson: locatorFailureJson(manifestPath, manifestSource,
        "deal.json: 'moduleRoots' entries '" + first + "' and '" + root.value
          + "' resolve to the same directory '" + converted.path + "'", range,
        'config.duplicate-root', ['moduleRoots'], 'distinct normalized root directories',
        converted.path) };
    }
    seenRoots.set(converted.path, root.value);
    convertedRoots.push({ configuredText: root.value, path: converted.path });
  }
  const completedExternals = [];
  for (const [specifier, spec] of manifest.externals) {
    const declarationText = spec.declaration.value;
    const absoluteText = declarationText.startsWith('/')
      ? declarationText : joinPathText(directory, declarationText);
    const converted = canonicalizeExisting(absoluteText);
    if (!converted.ok) {
      const range = sourceRange(manifestPath, spec.declaration.sourceRange);
      return { diagnosticsJson: locatorFailureJson(manifestPath, manifestSource,
        "deal.json: externals entry '" + specifier + "': declaration '"
          + declarationText + "' is not an existing regular readable file: "
          + converted.reason, range, 'config.declaration-file',
        ['externals', specifier, 'declaration'],
        'existing regular readable declaration file', declarationText) };
    }
    completedExternals.push({ specifier: specifier, path: converted.path,
      sourceRange: spec.declaration.sourceRange });
  }
  const seenDeclarations = new Map();
  for (let i = 0; i < completedExternals.length; i++) {
    const completed = completedExternals[i];
    const first = seenDeclarations.get(completed.path);
    if (first !== undefined) {
      const range = sourceRange(manifestPath, completed.sourceRange);
      return { diagnosticsJson: locatorFailureJson(manifestPath, manifestSource,
        "deal.json: externals entries '" + first + "' and '" + completed.specifier
          + "' declare the same file '" + completed.path + "'", range,
        'config.duplicate-declaration-file',
        ['externals', completed.specifier, 'declaration'],
        'distinct declaration file per external specifier', completed.path) };
    }
    seenDeclarations.set(completed.path, completed.specifier);
  }
  const modules = {}, sourceFiles = {}, externals = {}, externalSourceFiles = {};
  for (let i = 0; i < convertedRoots.length; i++) {
    const sourceRoot = convertedRoots[i].path;
    if (!isExistingDirectory(sourceRoot)) {
      continue;
    }
    const files = fs.readdirSync(sourceRoot, { recursive: true })
      .filter(file => file.endsWith('.deal') && !file.endsWith('.d.deal')).sort();
    for (let j = 0; j < files.length; j++) {
      const file = files[j];
      const id = file.slice(0, -5).replaceAll(path.sep, '.');
      if (Object.hasOwn(modules, id)) throw Error('Duplicate module ' + id);
      sourceFiles[id] = path.join(sourceRoot, file);
      modules[id] = read(sourceFiles[id]);
    }
  }
  let entryId = Object.keys(sourceFiles).find(id =>
    path.resolve(sourceFiles[id]) === entryReal);
  let unclassifiedEntry = false;
  if (entryId === undefined) {
    if (manifestBytes === null) throw Error('Entry outside configured roots');
    const canonicalUri = pathToFileURL(entryReal).href;
    const moduleId = deploymentModuleId(manifestBytes, canonicalUri);
    const entrySource = read(entry);
    const gate = unclassifiedClassGateJson(entry, entrySource, directory);
    if (gate !== null) return { diagnosticsJson: gate };
    modules[moduleId] = entrySource;
    sourceFiles[moduleId] = entry;
    entryId = moduleId;
    unclassifiedEntry = true;
  }
  const source = modules[entryId];
  delete modules[entryId];
  modules[entryId] = source;
  for (let i = 0; i < completedExternals.length; i++) {
    const completed = completedExternals[i];
    externalSourceFiles[completed.specifier] = completed.path;
    externals[completed.specifier] = read(completed.path);
  }
  const discoveryFailure = discoveryFailureJson(entry,
    convertedRoots.map(root => root.path), externalSourceFiles, directory);
  if (discoveryFailure !== null) {
    return { diagnosticsJson: discoveryFailure };
  }
  return {
    languageVersion: manifest.languageVersion,
    projectRoot: directory,
    entryModule: entryId,
    moduleRootText: unclassifiedEntry ? ''
      : (configuredRoots.length ? configuredRoots[0].value : '.'),
    outputRoot: output,
    modules: modules,
    sourceFiles: sourceFiles,
    externals: externals,
    externalSourceFiles: externalSourceFiles
  };
}
// Extract the diagnostics JSON value without changing its whitespace/ordering.
function diagnosticBytes(raw) {
  const start = raw.indexOf('"diagnostics":') + '"diagnostics":'.length;
  let depth = 0, quoted = false, escaped = false;
  for (let i = start; i < raw.length; i++) {
    const ch = raw[i];
    if (quoted) { if (escaped) escaped = false; else if (ch === '\\') escaped = true; else if (ch === '"') quoted = false; }
    else if (ch === '"') quoted = true;
    else if (ch === '{' || ch === '[') depth++;
    else if ((ch === '}' || ch === ']') && --depth === 0) return raw.slice(start, i + 1);
  }
  throw Error('Missing diagnostics document');
}
function main(argv) {
  const [command, ...args] = argv;
  if (['lex', 'parse', 'check'].includes(command)) { process.stdout.write(runCommand([command, ...args])); return; }
  if (command === 'generate-ui') {
    const directory = args[0], framework = {};
    for (const name of ['core', 'store', 'actions', 'effects', 'interaction', 'reconcile', 'session']) framework[name] = read(path.join(root, '../ui/ui', name + '.deal'));
    const descriptor = { viewPath: directory + '/view.dealui', viewSource: read(directory + '/view.dealui'), dealPath: directory + '/app.deal', dealSource: read(directory + '/app.deal'), packSpecifier: './platform-ui.dealui-pack', packSource: read(directory + '/pack.dealui-pack'), framework };
    process.stdout.write(runCommand(['generate-ui', directory, JSON.stringify(descriptor)])); return;
  }
  if (command !== 'compile') throw Error('Expected compile, lex, parse, check or generate-ui');
  const option = name => { const i = args.indexOf(name); if (i < 0 || i + 1 >= args.length) throw Error('Missing ' + name); return args[i + 1]; };
  if (option('--backend') !== 'js') throw Error('Only the JS backend is supported');
  const output = path.resolve(option('--output')), diagnostics = path.resolve(option('--diagnostics-json'));
  const descriptor = projectInput(args[0], output);
  if (descriptor.diagnosticsJson) {
    write(diagnostics, descriptor.diagnosticsJson); process.exitCode = 1; return;
  }
  const raw = compileProjectJson(JSON.stringify(descriptor));
  const result = JSON.parse(raw);
  if (result.internalError) throw Error(result.internalError);
  const document = diagnosticBytes(raw), modules = result.modules;
  if (!modules) { write(diagnostics, document); process.exitCode = 1; return; }
  for (const module of modules) {
    const target = path.join(output, module.sourcePath);
    write(target, module.js); write(target.slice(0, -3) + '.deal.map.json', module.mapJson);
  }
  write(path.join(output, 'deal/runtime.js'), read(path.join(root, 'deal/runtime.js')));
  write(diagnostics, document);
}
module.exports = { main, projectInput, diagnosticBytes };
if (require.main === module) {
  try { main(process.argv.slice(2)); }
  catch (error) { console.error(error.stack); process.exitCode = 2; }
}
