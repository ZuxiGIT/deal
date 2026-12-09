const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
require('./host-loader.cjs');
const { UiParser } = require('./src/dealui/parser.ets');
const { UiDiagnostic } = require('./src/dealui/diagnostic.ets');
const { inspectUiWire, generateUiWire } = require('./src/dealui/generate-ui.ets');
const { SyntaxSource } = require('./src/parser/syntax-source.ets');
const { compileProjectJson } = require('./src/project/compile.ets');
const { CallExpr, IdentifierExpr, MemberAccessExpr, LiteralExpr, StringLiteral } = require('./src/ast/nodes.ets');

// Fresh current production classes only. The frozen UI/reference tests are
// separate consumers; never substitute their classes for this oracle.
const core = process.env.DEAL_UI_LITERAL_CORE_CLASSES;
const ui = process.env.DEAL_UI_LITERAL_UI_CLASSES;
const frameworkRoot = process.env.DEAL_UI_LITERAL_UI_ROOT;
const evidence = process.env.DEAL_UI_LITERAL_EVIDENCE;
assert.ok(core && ui && frameworkRoot && evidence, 'Set DEAL_UI_LITERAL_{CORE_CLASSES,UI_CLASSES,UI_ROOT,EVIDENCE}');
assert.ok(fs.existsSync(path.join(core, 'deal/amend/SourcePrinter.class')));
assert.ok(fs.existsSync(path.join(ui, 'deal/ui/UiCheckedSource.class')));
const work = fs.mkdtempSync(path.join(evidence, 'ui-literals-'));
const out = path.join(work, 'classes');
const empty = path.join(work, 'empty-sourcepath');
fs.mkdirSync(out); fs.mkdirSync(empty);
const jvm = [core, ui].join(path.delimiter);
function command(program, args) {
  const result = spawnSync(program, args, { encoding: 'utf8', timeout: 30000 });
  assert.ifError(result.error);
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, '');
  return result.stdout;
}
command('javac', ['--release', '25', '-proc:none', '-implicit:none', '-sourcepath', empty,
  '-cp', jvm, '-d', out, path.join(__dirname, 'test-tools/UiLiteralOracle.java')]);
function oracle(mode, file, ...args) {
  const raw = command('java', ['-cp', [out, jvm].join(path.delimiter), 'UiLiteralOracle', mode, file, ...args]);
  fs.writeFileSync(file + '.' + mode + '.jvm', raw);
  return raw;
}
function fixture(name, source) {
  const file = path.join(work, name);
  fs.writeFileSync(file, source);
  return file;
}
const span = s => [s.file, s.line, s.column, s.endLine, s.endColumn];
const imports = module => module.imports.map(i => [i.alias, i.specifier, span(i.span)]);
const literal = expr => [expr.type, expr.value, span(expr.span)];
const escapedImport = String.raw`import * as ui from './pl\u0061tform.dealui-pack';`;
const simplePack = 'export class Props { value: string; } export component Text(props: Props): View;';
const app = 'export class State {} export function initialState(): State { return {}; }';
const packSpecifier = './platform.dealui-pack';
const framework = new Map(['core', 'store', 'actions', 'effects', 'interaction', 'reconcile', 'session']
  .map(name => [name, fs.readFileSync(path.join(frameworkRoot, 'ui', name + '.deal'), 'utf8')]));
const view = body => `import * as app from "./app";\r\n${escapedImport}\r\n// @ui-root\r\nexport view Main(state: app.State): View {\r\n${body}\r\n}`;
const wireArgs = (file, source, appFile, pack = simplePack) => [file, source, appFile, app, packSpecifier, pack, framework];

const spellings = [
  [String.raw`"\u0041\u{1f600}\x42\uD800\uDFFF"`, 'A😀B\ud800\udfff'],
  [String.raw`'\0\b\t\n\v\f\r\"\'\\'`, '\0\b\t\n\v\f\r"\'\\'],
  [String.raw`"\\u0041\\u{1f600}\uD800/\uDFFF"`, String.raw`\u0041\u{1f600}` + '\ud800/\udfff'],
  ['"😀left\\\r\nmiddle\\\nnext\\\rend"', '😀leftmiddlenextend'],
  ['"// @ui-root"', '// @ui-root'],
  ['""', ''],
];

test('current JVM and strict UI agree on decoded imports and all literal units and ranges', () => {
  const source = escapedImport + '\r\n/* // @ui-root */\r\n'
    + 'view Helper(): View { ui.Text(value: "// @ui-root") }\r\n'
    + '// @ui-root\r\nexport view Main(): View {\r\n  /* 😀 */ '
    + spellings.map(([text]) => `ui.Text(value: ${text});`).join(' ') + '\r\n}';
  const file = fixture('literals.dealui', source);
  const module = UiParser.parseViews(file, source);
  const result = [imports(module), module.views.map(v => [v.name, v.root, v.exported, span(v.span),
    v.nodes.map(n => [n.name, span(n.span), literal(n.arguments_.get('value'))])])];
  fs.writeFileSync(file + '.views.arkts', JSON.stringify(result));
  assert.deepEqual(result, JSON.parse(oracle('views', file)));
  assert.equal(module.source, source);
  assert.equal(module.imports[0].specifier, packSpecifier);
  assert.deepEqual(module.views.map(v => v.root), [false, true]);
  assert.deepEqual(module.views[1].nodes.map(n => n.arguments_.get('value').value), spellings.map(([, value]) => value));
  assert.deepEqual(span(module.views[1].nodes[0].arguments_.get('value').span), [file, 6, 27, 6, 59]);
});

test('pack import, version, default, token and capability share the validated string path', () => {
  const source = String.raw`import * as vendor from './v\x65ndor'; pack version '\u0031';
export class Props { value: string = '\u{1f600}'; }
export token Label: string = '\x42\v';
export component Text(props: Props): View { capability 't\u0065xt'; }`;
  const file = fixture('literals.dealui-pack', source);
  const pack = UiParser.parsePack(file, source);
  const result = [imports(pack), pack.version, literal(pack.classes.get('Props').fields[0].defaultValue),
    literal(pack.tokens.get('Label').value), pack.components.get('Text').contracts[0].name];
  fs.writeFileSync(file + '.pack.arkts', JSON.stringify(result));
  assert.deepEqual(result, JSON.parse(oracle('pack', file)));
  assert.deepEqual([result[0][0][1], result[1], result[2][1], result[3][1], result[4]],
    ['./vendor', '1', '😀', 'B\v', 'text']);
});

function failure(file, mode, action, wire, expectedCode, expectedLine, expectedColumn) {
  const expected = JSON.parse(oracle(mode, file));
  assert.equal(expected[0], expectedCode);
  assert.deepEqual(expected[2].slice(0, 3), [file, expectedLine, expectedColumn]);
  assert.throws(action, error => {
    assert.ok(error instanceof UiDiagnostic);
    const result = [error.code, error.message, span(error), error.expected, error.actual, error.repairArtifact, []];
    fs.writeFileSync(file + '.strict.arkts', JSON.stringify(result));
    assert.deepEqual(result, expected);
    return true;
  });
  const strict = JSON.parse(generateUiWire(...wire));
  const inspect = JSON.parse(inspectUiWire(...wire));
  fs.writeFileSync(file + '.wire.arkts', JSON.stringify({ strict, inspect }));
  assert.equal(strict.source, null); assert.equal(strict.augmentation, null); assert.equal(strict.checked, null);
  assert.equal(strict.internalError, null); assert.equal(inspect.internalError, null); assert.equal(inspect.truncated, false);
  const [code, message, [name, startLine, startColumn, endLine, endColumn], expect, actual, repairArtifact, notes] = expected;
  const diagnostic = { code, severity: 'error', message, range: { file: name, startLine, startColumn, endLine, endColumn },
    expected: expect, actual, repairArtifact, notes };
  assert.deepEqual(strict.diagnostics, [diagnostic]);
  assert.deepEqual(inspect.diagnostics, [diagnostic]);
}

for (const [name, text] of Object.entries({
  unknown: String.raw`"\q"`, hexShort: String.raw`'\x4'`, unicodeShort: String.raw`"\u004"`,
  emptyPoint: String.raw`"\u{}"`, outOfRange: String.raw`"\u{110000}"`, missingBrace: String.raw`"\u{1f600"`,
  zeroDigit: String.raw`"\09"`, rawCrLf: '"raw\r\nnewline"', rawLf: "'raw\nnewline'", multipleErrors: String.raw`"\q\xQ"`,
})) test(`strict and inspection preserve current malformed ${name} diagnostic`, () => {
  const source = view(`/* 😀 */ ui.Text(value: ${text})`);
  const file = fixture(`${name}.dealui`, source);
  failure(file, 'views', () => UiParser.parseViews(file, source), wireArgs(file, source, path.join(work, 'app.deal')),
    'UI1012', 5, 25);
});

for (const [name, text] of Object.entries({ eof: '"missing', eofSlash: '"missing\\' })) test(`strict and inspection preserve ${name} diagnostic`, () => {
  const source = 'view V(): View { /* 😀 */ ui.Text(value: ' + text;
  const file = fixture(`${name}.dealui`, source);
  failure(file, 'views', () => UiParser.parseViews(file, source), wireArgs(file, source, path.join(work, 'app.deal')),
    'UI1012', 1, 42);
});

test('malformed escaped import is located after a preceding CRLF continuation', () => {
  const source = 'import * as app from "./a\\\r\npp"; import * as ui from "\\xQ0";\r\nview V(): View {}';
  const file = fixture('bad-import.dealui', source);
  failure(file, 'views', () => UiParser.parseViews(file, source), wireArgs(file, source, path.join(work, 'app.deal')),
    'UI1012', 2, 26);
});

test('malformed escaped pack uses the pack region, not the view or synthetic source', () => {
  const source = view('ui.Text(value: "ok")');
  const viewFile = fixture('pack-consumer.dealui', source);
  const appFile = path.join(work, 'pack-consumer.deal');
  const pack = '/* 😀 */\r\npack version "\\u12";';
  const file = fixture('pack-consumer.deal.pack', pack);
  failure(file, 'pack', () => UiParser.parsePack(file, pack), wireArgs(viewFile, source, appFile, pack), 'UI1012', 2, 14);
});

for (const [name, text] of Object.entries({ member: 'state?.value', index: 'state?.[0]', call: 'state?.()' })) test(`UI rejects optional ${name}, even with canonical core literals`, () => {
  const source = view(`/* 😀 */ ui.Text(value: "\\u0041" + ${text})`);
  const file = fixture(`optional-${name}.dealui`, source);
  failure(file, 'views', () => UiParser.parseViews(file, source), wireArgs(file, source, path.join(work, 'app.deal')),
    'UI1028', 5, 41);
});

test('generation consumes resolved imports and re-emits every decoded string without changing data', () => {
  const body = spellings.slice(0, 4).map(([text]) => `ui.Text(value: ${text})`).join('\r\n');
  const source = view(`ui.Column() {\r\n${body}\r\n}`);
  const file = fixture('generation.dealui', source);
  const appFile = fixture('app.deal', app);
  const pack = simplePack + ' export class Layout {} export component Column(props: Layout): View { children optional; }';
  const packFile = fixture('platform.dealui-pack', pack);
  const generated = JSON.parse(generateUiWire(...wireArgs(file, source, appFile, pack)));
  fs.writeFileSync(file + '.generate.arkts', JSON.stringify(generated));
  assert.equal(generated.internalError, null);
  assert.deepEqual(generated.diagnostics, []);
  assert.deepEqual(JSON.parse(inspectUiWire(...wireArgs(file, source, appFile, pack))),
    { diagnostics: [], internalError: null, truncated: false });
  const expected = oracle('generate', file, appFile, packFile, packSpecifier, frameworkRoot);
  // The two generators have different module layouts. Parse both complete
  // outputs through the actual core grammar, then compare the AST values
  // handed to the Text prop constructors rather than rewriting output bytes.
  for (const [label, text] of [['arkts', generated.source], ['jvm', expected]]) {
    const parsed = SyntaxSource.parse(text, label + '.deal');
    assert.deepEqual(parsed.diagnostics(), []);
    const strings = [];
    function collect(node) {
      if (!node || typeof node !== 'object') return;
      if (node instanceof CallExpr) {
        const callee = node.callee;
        if ((callee instanceof IdentifierExpr && callee.name === 'stringProp')
            || (callee instanceof MemberAccessExpr && callee.field === 'stringProp')) {
          const [name, value] = node.args;
          assert.ok(name instanceof LiteralExpr && name.value instanceof StringLiteral);
          assert.equal(name.value.value, 'value');
          assert.ok(value instanceof LiteralExpr && value.value instanceof StringLiteral);
          strings.push(value.value.value);
        }
      }
      for (const value of Object.values(node)) collect(value);
    }
    const statements = parsed.parsed.program.statements.map(s => s.declaration ?? s);
    const viewFunctions = statements.filter(s => ['view_Main', 'keyedView_Main'].includes(s.name));
    assert.ok(viewFunctions.length > 0);
    for (const fn of viewFunctions) collect(fn);
    assert.deepEqual(strings, spellings.slice(0, 4).map(([, value]) => value), label);
  }
});

// Compile and execute the actual generated outputs, without patching their
// different module layouts or extracting/evaluating individual expressions.
function executeView(source, augmentation, directory, frameworkDir, flattened) {
  fs.mkdirSync(directory, { recursive: true });
  fs.writeFileSync(path.join(directory, 'app.deal'), app + augmentation);
  fs.writeFileSync(path.join(directory, 'generated.deal'), source);
  let output = directory;
  if (flattened) {
    const modules = { app: app + augmentation, generated: source };
    const report = JSON.parse(compileProjectJson(JSON.stringify({
      languageVersion: '1.6', moduleRootText: 'src', outputRoot: directory, entryModule: 'generated', modules,
      sourceFiles: { app: path.join(directory, 'app.deal'), generated: path.join(directory, 'generated.deal') }, externals: {},
    })));
    fs.writeFileSync(path.join(directory, 'report.json'), JSON.stringify(report));
    assert.equal(report.internalError, null);
    assert.equal(report.diagnostics.status, 'accepted', JSON.stringify(report.diagnostics));
    for (const artifact of report.modules) fs.writeFileSync(path.join(directory, artifact.sourcePath), artifact.js);
    fs.mkdirSync(path.join(directory, 'deal'));
    fs.copyFileSync(path.join(__dirname, '../deal/runtime.js'), path.join(directory, 'deal/runtime.js'));
  } else {
    fs.mkdirSync(path.join(directory, 'ui'));
    for (const name of ['core', 'store', 'actions', 'effects', 'reconcile', 'session']) {
      fs.copyFileSync(path.join(frameworkDir, 'ui', name + '.deal'), path.join(directory, 'ui', name + '.deal'));
    }
    fs.writeFileSync(path.join(directory, 'deal.json'), '{"languageVersion":"1.6","moduleRoots":["."]}');
    output = path.join(directory, 'out');
    const run = spawnSync('java', ['-Ddeal.home=' + path.resolve(__dirname, '..'), '-cp', core, 'deal.Main',
      'compile', path.join(directory, 'generated.deal'), '--backend', 'js', '--output', output,
      '--diagnostics-json', path.join(directory, 'report.json')], { encoding: 'utf8', timeout: 30000 });
    fs.writeFileSync(path.join(directory, 'compile.log'), run.stdout + run.stderr);
    assert.ifError(run.error); assert.equal(run.status, 0, run.stderr);
  }
  const run = spawnSync(process.execPath, ['-e', `
    const e = require('./generated.js');
    const tree = e.view_Main.$f('root', e.bridgeInitialState.$f());
    process.stdout.write(JSON.stringify(tree.children.map(n => n.props[0].stringValue)));
  `], { cwd: output, encoding: 'utf8', timeout: 30000 });
  fs.writeFileSync(path.join(directory, 'executed.json'), run.stdout);
  assert.ifError(run.error); assert.equal(run.status, 0, run.stderr); assert.equal(run.stderr, '');
  return run.stdout;
}

const namespaceStrings = [
  ['"core.example"', 'core.example'],
  [String.raw`'\u0063ore.example'`, 'core.example'],
  ['"store.finish store.reject store.dispose store.commit actions.route actions.other effects.start reconcile.plan"',
    'store.finish store.reject store.dispose store.commit actions.route actions.other effects.start reconcile.plan'],
  [String.raw`"\u0073tore.finish \x61ctions.route \u0065ffects.start \u0072econcile.plan"`,
    'store.finish actions.route effects.start reconcile.plan'],
  ['"😀core.\\\r\nexample \\uD800 export function route("', '😀core.example \ud800 export function route('],
  [String.raw`"\\u0063ore.example \"core.example\""`, '\\u0063ore.example "core.example"'],
];

function namespaceRoundtrip(name, frameworkDir, supplied, prefix) {
  const directory = path.join(work, name);
  fs.mkdirSync(directory);
  const source = view(`ui.Column() {\r\n${namespaceStrings.map(([text]) => `ui.Text(value: ${text})`).join('\r\n')}\r\n}`);
  const viewFile = path.join(directory, 'view.dealui');
  const appFile = path.join(directory, 'app.deal');
  const packFile = path.join(directory, 'platform.dealui-pack');
  const pack = simplePack + ' export class Layout {} export component Column(props: Layout): View { children optional; }';
  fs.writeFileSync(viewFile, source); fs.writeFileSync(appFile, app); fs.writeFileSync(packFile, pack);
  const parsed = UiParser.parseViews(viewFile, source);
  const expected = namespaceStrings.map(([, value]) => value);
  assert.deepEqual(parsed.views[0].nodes[0].children.map(n => n.arguments_.get('value').value), expected);
  const generated = JSON.parse(generateUiWire(viewFile, source, appFile, app, packSpecifier, pack, supplied));
  assert.equal(generated.internalError, null); assert.deepEqual(generated.diagnostics, []);
  assert.deepEqual(JSON.parse(inspectUiWire(...wireArgs(viewFile, source, appFile, pack))),
    { diagnostics: [], internalError: null, truncated: false });
  const jvmSource = oracle('generate', viewFile, appFile, packFile, packSpecifier, frameworkDir);
  const actual = executeView(generated.source, generated.augmentation, path.join(directory, 'arkts'), frameworkDir, true);
  const reference = executeView(jvmSource, '', path.join(directory, 'jvm'), frameworkDir, false);
  const values = expected.map(value => prefix + value);
  assert.deepEqual(JSON.parse(reference), values);
  assert.deepEqual(JSON.parse(actual), values);
  assert.equal(actual, reference);
  return generated.source;
}

test('namespace-shaped plain and escaped UI literals survive complete generation and execution', () => {
  namespaceRoundtrip('namespace-props', frameworkRoot, framework, '');
});

test('framework flattening edits code tokens, not string or comment contents', () => {
  // A supplied framework fixture, not a change to the actual framework checkout.
  // Exercise the same import removal, namespace removal, export removal and
  // private function renames on the real modules with literal-bearing additions.
  const root = path.join(work, 'literal-framework');
  fs.mkdirSync(path.join(root, 'ui'), { recursive: true });
  const supplied = new Map(framework);
  const prefix = 'core.example export function finish( function reject( function dispose( function route( ';
  supplied.set('core', supplied.get('core').replace('stringValue: value ,numberValue: 0.0',
    'stringValue: ' + JSON.stringify(prefix) + ' + value ,numberValue: 0.0'));
  const marker = '/* core.example export function finish( function reject( function dispose( function route( */';
  for (const module of ['store', 'actions', 'reconcile']) {
    const label = module + 'LiteralProbe';
    supplied.set(module, supplied.get(module) + '\r\n' + marker + '\r\nexport function ' + label
      + '(): string { return ' + JSON.stringify(prefix) + '; }\r\n');
  }
  // A template is also a lexical token: preserve its text, but still flatten
  // actual code inside its interpolation using the core template scanner.
  supplied.set('reconcile', supplied.get('reconcile')
    + 'export function templateProbe(): string { return `core.example ${core.noKey().kind} ${`export ${core.stringKey("core.example").stringValue}`}`; }\r\n');
  for (const [name, text] of supplied) fs.writeFileSync(path.join(root, 'ui', name + '.deal'), text);
  // Preserve the actual additional framework declarations used by current UI checking.
  fs.copyFileSync(path.join(frameworkRoot, 'ui/values.deal'), path.join(root, 'ui/values.deal'));
  fs.mkdirSync(path.join(root, 'ui/host'));
  fs.copyFileSync(path.join(frameworkRoot, 'ui/host/storage.d.deal'), path.join(root, 'ui/host/storage.d.deal'));
  const generated = namespaceRoundtrip('namespace-framework', root, supplied, prefix);
  const parsed = SyntaxSource.parse(generated, 'flattened.deal');
  assert.deepEqual(parsed.diagnostics(), []);
  for (const name of ['store', 'actions', 'reconcile']) {
    const fn = parsed.parsed.program.statements.find(s => s.name === name + 'LiteralProbe');
    assert.equal(fn.body.statements[0].expr.value.value, prefix);
  }
  assert.equal(generated.split(marker).length - 1, 3);
  assert.ok(generated.includes('return `core.example ${noKey().kind} ${`export ${stringKey("core.example").stringValue}`}`;'));
});
