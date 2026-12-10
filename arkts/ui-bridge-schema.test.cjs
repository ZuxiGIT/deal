const assert = require('node:assert/strict');
const { execFileSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');
const { generateUiChecked, generateUi, UiGenerationSources } = require('./src/dealui/generate-ui.ets');
const { compileProjectJson } = require('./src/project/compile.ets');

const core = process.env.DEAL_UI_CHECKPOINT_CORE_CLASSES;
const ui = process.env.DEAL_UI_CHECKPOINT_UI_CLASSES;
assert.ok(core && ui, 'Set DEAL_UI_CHECKPOINT_CORE_CLASSES and DEAL_UI_CHECKPOINT_UI_CLASSES');
const frameworkRoot = process.env.DEAL_UI_ROOT || path.resolve(__dirname, '../../ui');
const framework = new Map(['core', 'store', 'actions', 'effects', 'interaction', 'reconcile', 'session']
  .map(name => [name, fs.readFileSync(path.join(frameworkRoot, 'ui', name + '.deal'), 'utf8')]));
const view = 'import * as app from "./app";\nimport * as ui from "./test.dealui-pack";\n'
  + '// @ui-root\nexport view Main(state: app.State): View { ui.Button() }';
const pack = 'export class Props {}\nexport component Button(props: Props): View {}\n';
const initial = 'export function initialState(): State { return {value: 3}; }\n';
const state = 'export class State { value: number; }\n' + initial;
const schemaLine = source => source.match(/^export function bridgeSchemaDigest\(\): string \{ return "[0-9a-f]{64}"; \}$/m)?.[0];

function generationSources(app, declarations, schema, appPath, dependencies) {
  const frameworkFiles = new Map([...framework.keys()].map(name => [name, 'ui/' + name + '.deal']));
  const sources = new Map([[appPath, app]]);
  for (const [name, text] of framework) sources.set(frameworkFiles.get(name), text);
  for (const [, file, text] of [...declarations, ...dependencies]) sources.set(file, text);
  const targets = new Map([...sources.keys()].map(file => [file, new Map()]));
  targets.get('ui/reconcile.deal').set('./core', 'ui/core.deal');
  for (const [specifier, file] of [...declarations, ...dependencies]) {
    if (app.includes('from "' + specifier + '"')) targets.get(appPath).set(specifier, file);
  }
  const files = schema ? new Map(declarations.map(([specifier, file]) => [specifier, file])) : null;
  return new UiGenerationSources(sources, targets, frameworkFiles, new Map(), files);
}

function generate(app, packText, declarations, schema = true, appPath = 'app.deal', dependencies = []) {
  const result = generateUiChecked(path.join(path.dirname(appPath), 'app.dealui'), view, appPath, './test.dealui-pack', packText,
    generationSources(app, declarations, schema, appPath, dependencies));
  assert.deepEqual(result.diagnostics, []);
  return result.generated;
}

test('checked bridge digest matches the JVM generator and responds to exact schema inputs', t => {
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-bridge-schema-'));
  t.after(() => fs.rmSync(scratch, { recursive: true, force: true }));
  const classes = path.join(scratch, 'classes');
  const empty = path.join(scratch, 'empty');
  fs.mkdirSync(classes); fs.mkdirSync(empty);
  const jvm = [core, ui].join(path.delimiter);
  execFileSync('javac', ['-proc:none', '-implicit:none', '-sourcepath', empty, '-cp', jvm,
    '-d', classes, path.join(__dirname, 'test-tools/BridgeSchemaOracle.java')]);
  function compare(name, app, packText = pack, declarations = [], dependencies = []) {
    const fixture = path.join(scratch, name);
    fs.mkdirSync(fixture);
    for (const [file, text] of [['app.deal', app], ['app.dealui', view], ['test.dealui-pack', packText],
      ...[...declarations, ...dependencies].map(([, file, text]) => [file, text])]) {
      fs.writeFileSync(path.join(fixture, file), text);
    }
    const jvmLine = execFileSync('java', ['-cp', [classes, jvm].join(path.delimiter), 'BridgeSchemaOracle',
      fixture, frameworkRoot, ...declarations.flatMap(([specifier, file]) => [specifier, file])], { encoding: 'utf8' });
    const appPath = path.join(fixture, 'app.deal');
    const units = dependencies.map(([specifier, file, text]) => [specifier, path.join(fixture, file), text]);
    const generated = generate(app, packText, declarations, true, appPath, units);
    const line = schemaLine(generated.source);
    assert.ok(line, name);
    assert.equal(line + '\n', jvmLine, name);
    const legacy = generate(app, packText, declarations, false, appPath, units);
    assert.equal(generated.source.replace(line + '\n', ''), legacy.source, name);
    assert.equal(generated.augmentation, legacy.augmentation, name);
    return line;
  }
  const base = compare('base', state);
  assert.equal(compare('body', state.replace('value: 3', 'value: 9')), base);
  assert.notEqual(compare('pack', state, pack + '\n'), base);
  const shapes = 'export class State { value: number; rows?: readonly ((string | null)[] | undefined)[]; '
    + 'callback?: (input: (number | undefined)[]) => Promise<string | null>; raw?: unknown | undefined; }\n'
    + 'class Private { lookup: Record<string, string>; nested: State[] | undefined; }\n' + initial;
  const shape = compare('shapes', shapes);
  assert.equal(compare('absence', shapes.replace('rows?:', 'rows:').replace('return {value: 3}', 'return {value: 3, rows: []}')), shape);
  assert.notEqual(compare('nullability', shapes.replace('string | null', 'string | undefined')), shape);
  const first = ['host/z', 'z.d.deal', 'export class Z { value: number; }\r\n// café 🛰\r\n'];
  const second = ['host/a', 'a.d.deal', 'export class A { value: string; }\n'];
  const imported = 'import * as remote from "host/z";\n' + state + 'class Private { payload?: remote.Z; }\n';
  const withDecls = compare('decls', imported, pack, [first, second]);
  assert.equal(compare('reordered-decls', imported, pack, [second, first]), withDecls);
  assert.notEqual(compare('unused-decl-edit', imported, pack, [first, [second[0], second[1], second[2] + '\n']]), withDecls);
  assert.equal(compare('alias-rename', imported.replaceAll('remote', 'provider'), pack, [first, second]), withDecls);
  const deps = [['./models', 'models.deal', 'export class Row { value: number; }']];
  const relative = 'import * as model from "./models";\n' + state
    + 'class Private { row?: model.Row; callback?: (item: model.Row) => model.Row; }\n';
  compare('relative', relative, pack, [], deps);
  assert.throws(() => generate(relative, pack, [], true, 'app.deal', deps), /requires an absolute application path/);
});

test('digest is opt-in and is an actual generated DEAL export', () => {
  const generated = generate(state, pack, []);
  assert.ok(schemaLine(generated.source));
  assert.equal(schemaLine(generate(state, pack, [], false).source), undefined);
  assert.equal(schemaLine(generateUi('app.dealui', view, 'app.deal', state, './test.dealui-pack', pack, framework).source), undefined);
  const report = JSON.parse(compileProjectJson(JSON.stringify({
    languageVersion: '1.6', moduleRootText: 'src', outputRoot: 'out', entryModule: 'entry',
    modules: { app: state + generated.augmentation, entry: generated.source },
    sourceFiles: { app: 'app.deal', entry: 'entry.deal' }, externals: {},
  })));
  assert.equal(report.internalError, null);
  assert.equal(report.diagnostics.status, 'accepted', JSON.stringify(report.diagnostics));
  assert.match(report.modules.find(module => module.modulePath === 'entry').js, /bridgeSchemaDigest/);
});

test('schema inputs require a complete, consistent declaration inventory when opted in', () => {
  const sources = new Map([['a.d.deal', 'export class A {}'], ['b.d.deal', 'export class B {}']]);
  const inventory = files => new UiGenerationSources(sources, new Map(), new Map(),
    new Map([['a.d.deal', 'host/a']]), new Map(files));
  assert.throws(() => inventory([['host/a', 'a.d.deal']]), /Missing supplied schema declaration: b.d.deal/);
  assert.throws(() => inventory([['host/a', 'b.d.deal'], ['host/b', 'a.d.deal']]), /Inconsistent supplied schema declaration: host\/a/);
  assert.throws(() => inventory([['host/a', 'a.d.deal'], ['host/b', 'a.d.deal']]), /Invalid supplied schema declaration: host\/b/);
});

test('schema declaration inventory agrees with the checked import selections', () => {
  const app = 'import * as remote from "host/a";\n' + state + 'class Private { payload?: remote.Row; }\n';
  const declarations = [
    ['host/a', 'a.d.deal', 'export class Row { value: number; }'],
    ['host/b', 'b.d.deal', 'export class Row { value: string; }'],
  ];
  const generateContext = context => generateUiChecked('app.dealui', view, 'app.deal', './test.dealui-pack', pack, context);
  const context = generationSources(app, declarations, true, 'app.deal', []);
  assert.ok(schemaLine(generateContext(context).generated.source));
  context.importTargets.get('app.deal').set('host/a', 'b.d.deal');
  assert.throws(() => generateContext(context), /Inconsistent schema declaration import: app\.deal -> host\/a/);
  const legacy = generationSources(app, declarations, false, 'app.deal', []);
  legacy.importTargets.get('app.deal').set('host/a', 'b.d.deal');
  assert.equal(schemaLine(generateContext(legacy).generated.source), undefined);
});
