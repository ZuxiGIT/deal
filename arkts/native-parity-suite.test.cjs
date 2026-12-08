const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { transpileSource } = require('./host-loader.cjs');
const { compileProjectJson } = require('./src/project/compile.ets');
const { projectInput } = require('./host-run.cjs');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');
const classpath = frozenJvmClasses();

const repoRoot = path.resolve(__dirname, '..');
const harnessRoot = path.join(__dirname, 'test-harness/entry/src/main/ets');
const casesPath = path.join(harnessRoot, 'parity/native-parity-cases.ets');
const runnerPath = path.join(harnessRoot, 'parity/native-parity.ets');

function loadModule(file, requireFn) {
  const js = transpileSource(fs.readFileSync(file, 'utf8'), file);
  const moduleObj = { exports: {} };
  const fn = new Function('exports', 'module', 'require', js);
  fn(moduleObj.exports, moduleObj, requireFn
    || (request => { throw Error('unexpected module request: ' + request); }));
  return moduleObj.exports;
}

const casesApi = loadModule(casesPath);
const runnerApi = loadModule(runnerPath, request => {
  if (request === '../compiler/project/compile') {
    return { compileProjectJson };
  }
  if (request === './native-parity-cases') {
    return casesApi;
  }
  throw Error('unexpected runner import: ' + request);
});

function expectedRecords(baseRoot) {
  const records = [];
  for (const item of casesApi.nativeParityCasesAt(baseRoot)) {
    const report = compileProjectJson(item.inputJson);
    const record = new casesApi.NativeParityRecord(item.id, item.command, report);
    records.push({
      id: item.id,
      command: item.command,
      report,
      line: casesApi.serializeNativeParityRecord(record),
    });
  }
  return records;
}

function splitChunkLine(line) {
  const fields = [];
  let start = 0;
  for (let i = 0; i < 6; i++) {
    const at = line.indexOf('|', start);
    assert.ok(at >= 0, 'chunk line separator');
    fields.push(line.slice(start, at));
    start = at + 1;
  }
  fields.push(line.slice(start));
  return fields;
}

function artifacts(directory) {
  if (!fs.existsSync(directory)) {
    return {};
  }
  const files = fs.readdirSync(directory, { recursive: true })
    .filter(file => fs.statSync(path.join(directory, file)).isFile());
  return Object.fromEntries(files.map(file =>
    [file, fs.readFileSync(path.join(directory, file), 'utf8')]));
}

function invoke(command, args) {
  const result = spawnSync(command, args, {
    cwd: repoRoot, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, timeout: 120000,
  });
  if (result.error) {
    throw result.error;
  }
  return result;
}

test('native parity cases are compact v1.6 descriptors with fixed paths', () => {
  const cases = casesApi.nativeParityCases();
  assert.ok(cases.length >= 8 && cases.length <= 12, '8-12 compact cases');
  assert.equal(new Set(cases.map(item => item.id)).size, cases.length);
  let total = 0;
  for (const item of cases) {
    const descriptor = JSON.parse(item.inputJson);
    const root = '/native/parity/' + item.id;
    assert.equal(item.command, 'compile-project');
    assert.equal(descriptor.languageVersion, '1.6');
    assert.equal(descriptor.projectRoot, root);
    assert.equal(descriptor.entryModule, 'main');
    assert.equal(descriptor.moduleRootText, 'src');
    assert.equal(descriptor.outputRoot, root + '/out');
    assert.equal(descriptor.sourceFiles.main, root + '/src/main.deal');
    for (const file of Object.values(descriptor.sourceFiles)) {
      assert.ok(file.startsWith(root + '/src/'));
    }
    const report = compileProjectJson(item.inputJson);
    const compiled = JSON.parse(report);
    if (item.accepted) {
      assert.equal(compiled.internalError, null, item.id);
      assert.ok(Array.isArray(compiled.modules), item.id);
    } else {
      assert.equal(compiled.internalError, null, item.id);
      assert.equal(compiled.modules, null, item.id);
      assert.ok(compiled.diagnostics.diagnostics.length > 0, item.id);
    }
    total += Buffer.byteLength(casesApi.serializeNativeParityRecord(
      new casesApi.NativeParityRecord(item.id, item.command, report)));
  }
  assert.ok(total < 250 * 1024, 'suite stays below the 250KB result budget');
});

test('runner streams token-scoped records that reassemble exactly', () => {
  const firstToken = runnerApi.createNativeParityToken();
  const secondToken = runnerApi.createNativeParityToken();
  assert.notEqual(firstToken, secondToken);
  assert.ok(!firstToken.includes('|') && !secondToken.includes('|'));
  const token = 'suite-test-token';
  const expected = expectedRecords('/native/parity');
  const lines = [];
  const originalLog = console.log;
  console.log = line => { lines.push(String(line)); };
  try {
    assert.deepEqual(runnerApi.runNativeParitySuite(token), expected.map(item => item.line));
  } finally {
    console.log = originalLog;
  }

  const begin = lines.filter(line => line.startsWith('DEAL-SUITE-BEGIN|'));
  assert.equal(begin.length, 1);
  const beginFields = begin[0].split('|');
  assert.deepEqual(beginFields, ['DEAL-SUITE-BEGIN', token, '1', String(expected.length)]);

  const chunks = new Map();
  let lastSequence = -1;
  for (const line of lines) {
    if (!line.startsWith('DEAL-SUITE-CHUNK|')) {
      continue;
    }
    const fields = splitChunkLine(line);
    assert.equal(fields[1], token);
    const recordIndex = Number(fields[2]);
    const chunkIndex = Number(fields[3]);
    const sequence = Number(fields[4]);
    const length = Number(fields[5]);
    const payload = fields[6];
    assert.equal(sequence, lastSequence + 1);
    lastSequence = sequence;
    assert.equal(payload.length, length);
    const lastCode = payload.charCodeAt(payload.length - 1);
    assert.ok(!(lastCode >= 0xD800 && lastCode <= 0xDBFF), 'chunk must not end on a high surrogate');
    const key = recordIndex + ':' + chunkIndex;
    assert.ok(!chunks.has(key));
    chunks.set(key, payload);
  }

  const end = lines.filter(line => line.startsWith('DEAL-SUITE-END|'));
  assert.equal(end.length, 1);
  const endFields = end[0].split('|');
  assert.deepEqual(endFields, ['DEAL-SUITE-END', token, '1', String(expected.length),
    String(expected.length), String(lastSequence + 1)]);

  const reconstructed = [];
  for (let recordIndex = 0; recordIndex < expected.length; recordIndex++) {
    let text = '';
    for (let chunkIndex = 0; chunks.has(recordIndex + ':' + chunkIndex); chunkIndex++) {
      text += chunks.get(recordIndex + ':' + chunkIndex);
    }
    const record = JSON.parse(text);
    assert.deepEqual(record, {
      id: expected[recordIndex].id,
      command: expected[recordIndex].command,
      report: expected[recordIndex].report,
    });
    reconstructed.push(text);
  }
  assert.deepEqual(reconstructed, expected.map(item => item.line));

  const unicode = 'x'.repeat(1499) + '😀' + '𝄞'.repeat(10);
  const pieces = casesApi.chunkUtf16(unicode, 1500);
  assert.equal(pieces.join(''), unicode);
  for (const piece of pieces) {
    const code = piece.charCodeAt(piece.length - 1);
    assert.ok(!(code >= 0xD800 && code <= 0xDBFF));
  }
});

test('materialized descriptors match the frozen JVM at identical absolute paths', () => {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-native-parity-suite-'));
  try {
    for (const item of casesApi.nativeParityCasesAt(work)) {
      const descriptor = JSON.parse(item.inputJson);
      for (const [moduleId, file] of Object.entries(descriptor.sourceFiles)) {
        fs.mkdirSync(path.dirname(file), { recursive: true });
        fs.writeFileSync(file, descriptor.modules[moduleId]);
      }
      const manifestExternals = {};
      for (const [specifier, file] of Object.entries(descriptor.externalSourceFiles)) {
        fs.mkdirSync(path.dirname(file), { recursive: true });
        fs.writeFileSync(file, descriptor.externals[specifier]);
        manifestExternals[specifier] = {
          declaration: path.relative(descriptor.projectRoot, file),
        };
      }
      fs.mkdirSync(descriptor.projectRoot, { recursive: true });
      fs.writeFileSync(path.join(descriptor.projectRoot, 'deal.json'), JSON.stringify({
        languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
        externals: manifestExternals,
      }));

      const entry = descriptor.sourceFiles[descriptor.entryModule];
      const diagnostics = path.join(descriptor.projectRoot, 'diagnostics.json');
      const args = ['compile', entry, '--backend', 'js', '--output',
        descriptor.outputRoot, '--diagnostics-json', diagnostics];

      fs.rmSync(descriptor.outputRoot, { recursive: true, force: true });
      fs.rmSync(diagnostics, { force: true });
      const jvm = invoke('java', ['-cp', classpath, 'deal.Main', ...args]);
      const jvmDiagnostics = fs.readFileSync(diagnostics, 'utf8');
      const jvmArtifacts = artifacts(descriptor.outputRoot);

      fs.rmSync(descriptor.outputRoot, { recursive: true, force: true });
      fs.rmSync(diagnostics, { force: true });
      const host = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
      const hostDiagnostics = fs.readFileSync(diagnostics, 'utf8');
      const hostArtifacts = artifacts(descriptor.outputRoot);

      assert.equal(host.status, jvm.status, item.id + ' exit status');
      assert.equal(host.status, item.accepted ? 0 : 1, item.id + ' expected status');
      assert.equal(hostDiagnostics, jvmDiagnostics, item.id + ' diagnostics bytes');
      assert.deepEqual(hostArtifacts, jvmArtifacts, item.id + ' artifacts');
      // Discovery now transports the complete graph, including declaration
      // nodes. Assert its exact shape in addition to the existing descriptor
      // facts; emitted reports/artifacts above remain byte-for-byte compared.
      const nodes = [], edges = {}, implementations = {}, declarations = {};
      const pending = [descriptor.entryModule];
      for (let cursor = 0; cursor < pending.length; cursor++) {
        const provider = pending[cursor];
        const file = descriptor.sourceFiles[provider] || descriptor.externalSourceFiles[provider];
        if (nodes.includes(file)) continue;
        nodes.push(file); edges[file] = [];
        if (descriptor.sourceFiles[provider]) implementations[file] = provider;
        else declarations[file] = provider;
        const source = descriptor.modules[provider] || descriptor.externals[provider];
        const { Lexer } = require('./src/lexer/lexer.ets');
        const { Parser } = require('./src/parser/parser.ets');
        const { ImportDeclaration } = require('./src/ast/nodes.ets');
        const lexed = new Lexer(source, file, false, true).tokenize();
        const parsed = new Parser(lexed.tokens, file, lexed.directiveEvents, true).parse();
        for (const statement of parsed.program.statements) {
          if (!(statement instanceof ImportDeclaration)) continue;
          const raw = statement.modulePath;
          const target = Object.hasOwn(descriptor.externals, raw) ? raw
            : descriptor.resolvedImportTargets[provider][raw];
          pending.push(target);
          edges[file].push(descriptor.sourceFiles[target] || descriptor.externalSourceFiles[target]);
          descriptor.resolvedImportTargets[provider][raw] = target;
        }
      }
      descriptor.dependencyGraph = { nodes, edges, implementations, declarations };
      for (const provider of Object.keys(descriptor.externals)) {
        if (!descriptor.resolvedImportTargets[provider]) descriptor.resolvedImportTargets[provider] = {};
      }
      const discovered = JSON.parse(JSON.stringify(projectInput(entry, descriptor.outputRoot)));
      assert.deepEqual(discovered, descriptor, item.id + ' descriptor discovery');
      assert.deepEqual(Object.keys(discovered.dependencyGraph).sort(),
        ['declarations', 'edges', 'implementations', 'nodes'], item.id + ' complete required graph fields');
      for (const node of discovered.dependencyGraph.nodes) {
        assert.ok(Array.isArray(discovered.dependencyGraph.edges[node]), item.id + ' complete adjacency list');
        assert.notEqual(Object.hasOwn(discovered.dependencyGraph.implementations, node),
          Object.hasOwn(discovered.dependencyGraph.declarations, node), item.id + ' exact graph provider');
      }
      assert.equal(compileProjectJson(JSON.stringify(discovered)), compileProjectJson(item.inputJson),
        item.id + ' complete graph and absent optional graph retain exact report bytes');
    }
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
});
