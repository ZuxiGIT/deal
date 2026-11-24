#!/usr/bin/env node
// Host-only parity adapter. This exercises the canonical ArkTS algorithms under
// Node after syntax erasure; native Ark runtime verification is separate.
const fs = require('node:fs');
const path = require('node:path');
require('./host-loader.cjs');
const root = path.resolve(__dirname, '..');
const { runCommand } = require('./src/main.ets');
const { compileProjectJson, compileProjectSource } = require('./src/project/compile.ets');
const read = file => fs.readFileSync(file, 'utf8');
const write = (file, text) => { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text); };
function projectInput(entry, output) {
  entry = path.resolve(entry);
  let directory = path.dirname(entry);
  while (!fs.existsSync(path.join(directory, 'deal.json'))) {
    const parent = path.dirname(directory);
    if (parent === directory) throw Error('No project manifest for ' + entry);
    directory = parent;
  }
  const manifest = JSON.parse(read(path.join(directory, 'deal.json')));
  const modules = {}, sourceFiles = {}, externals = {};
  const roots = manifest.moduleRoots || ['.'];
  for (const name of roots) {
    const sourceRoot = path.resolve(directory, name);
    for (const file of fs.readdirSync(sourceRoot, { recursive: true }).filter(file => file.endsWith('.deal') && !file.endsWith('.d.deal')).sort()) {
      const id = file.slice(0, -5).replaceAll(path.sep, '.');
      if (Object.hasOwn(modules, id)) throw Error('Duplicate module ' + id);
      sourceFiles[id] = path.join(sourceRoot, file); modules[id] = read(sourceFiles[id]);
    }
  }
  const entryId = Object.keys(sourceFiles).find(id => sourceFiles[id] === entry);
  if (entryId === undefined) throw Error('Entry outside configured roots');
  const source = modules[entryId]; delete modules[entryId]; modules[entryId] = source;
  for (const [specifier, value] of Object.entries(manifest.externals || {})) externals[specifier] = read(path.resolve(directory, typeof value === 'string' ? value : value.declaration));
  return { moduleRootText: roots[0], outputRoot: output, modules, sourceFiles, externals };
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
  const entry = path.resolve(args[0]), output = path.resolve(option('--output')), diagnostics = path.resolve(option('--diagnostics-json'));
  const descriptor = projectInput(entry, output);
  let modules, document;
  if (Object.keys(descriptor.modules).length === 1 && Object.keys(descriptor.externals).length === 0) {
    const result = compileProjectSource(read(entry), entry, output);
    document = result.diagnosticsJson;
    if (result.emission) modules = result.emission.modules.map(m => ({ sourcePath: m.artifactRelativePath, js: m.source, mapJson: result.sourceMapJson }));
    else if (result.message) throw Error(result.message);
  } else {
    const raw = compileProjectJson(JSON.stringify(descriptor));
    const result = JSON.parse(raw);
    if (result.internalError) throw Error(result.internalError);
    document = diagnosticBytes(raw); modules = result.modules;
  }
  write(diagnostics, document);
  if (!modules) { process.exitCode = 1; return; }
  for (const module of modules) {
    const target = path.join(output, module.sourcePath);
    write(target, module.js); write(target.slice(0, -3) + '.deal.map.json', module.mapJson);
  }
  write(path.join(output, 'deal/runtime.js'), read(path.join(root, 'deal/runtime.js')));
  for (const name of ['console', 'json', 'math', 'string', 'table', 'time']) write(path.join(output, 'std', name + '.js'), read(path.join(root, 'std', name + '.js')));
}
module.exports = { main, projectInput, diagnosticBytes };
if (require.main === module) {
  try { main(process.argv.slice(2)); }
  catch (error) { console.error(error.stack); process.exitCode = 2; }
}
