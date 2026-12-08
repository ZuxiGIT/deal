const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');

const root = path.resolve(__dirname, '..');
const classes = frozenJvmClasses();
function invoke(command, args) {
  const result = spawnSync(command, args, {
    cwd: root, encoding: 'utf8', maxBuffer: 64 * 1024 * 1024, timeout: 120000,
  });
  if (result.error) throw result.error;
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}
function artifacts(directory) {
  if (!fs.existsSync(directory)) return {};
  return Object.fromEntries(fs.readdirSync(directory, { recursive: true })
    .filter(file => fs.statSync(path.join(directory, file)).isFile())
    .map(file => [file, fs.readFileSync(path.join(directory, file), 'utf8')]));
}
const main = body => `export function main(): void { ${body} }`;
const cases = {
  'substring-one-two-reversed': [main('console.log("abcdef".substring(2)); console.log("abcdef".substring(4, 1));'), 'cdef\nbcd\n'],
  'slice-one-two-reversed': [main('console.log("abcdef".slice(-2)); console.log("abcdef".slice(4, 1)); console.log("abcdef".slice(-4, -1));'), 'ef\n\ncde\n'],
  'substring-fractions-clamping': [main('console.log("abcdef".substring(1.9, 4.8)); console.log("abc".substring(-99, 99)); console.log("abc".substring(99));'), 'bcd\nabc\n\n'],
  'slice-fractions-clamping': [main('console.log("abcdef".slice(-4.9, -1.2)); console.log("abc".slice(-99, 99)); console.log("abc".slice(99));'), 'cde\nabc\n\n'],
  'nan-infinities-signed-zero': [main('let nan = Number("NaN"); let inf = Number("Infinity"); console.log("abc".substring(nan, inf)); console.log("abc".substring(inf, -inf)); console.log("abc".slice(-inf, inf)); console.log("abc".slice(nan, -0)); console.log("abc".slice(inf));'), 'abc\nabc\nabc\n\n\n'],
  'utf16-units': [main('let text = "A😀B"; console.log(String(text.substring(1, 2).length)); console.log(String(text.slice(2, 3).length)); console.log(text.substring(1, 2) + text.slice(2, 3)); console.log(String(text.split("").length)); console.log(text.split("").join(""));'), '1\n1\n😀\n4\nA😀B\n'],
  'split-literal-and-empty': [main('console.log(",a,,b,".split(",").join("|")); console.log("a.b.c".split(".").join("|")); console.log("abc".split("x").join("|")); console.log(String("".split("").length)); console.log(String("".split(",").length)); console.log("aaaaa".split("aa").join("|"));'), '|a||b|\na|b|c\nabc\n0\n1\n||a\n'],
  'split-fresh-mutable-result': [main('let text = "a,b"; let first = text.split(","); let second: readonly string[] = text.split(","); first.push("c"); console.log(first.join("|")); console.log(String(second.length)); console.log(text);'), 'a|b|c\n2\na,b\n'],
  'receiver-arguments-once-order': ['class State { trace: string; } function text(s: State): string { s.trace += "r"; return "abcdef"; } function start(s: State): number { s.trace += "s"; return 1; } function end(s: State): number { s.trace += "e"; return 3; } function separator(s: State): string { s.trace += "p"; return "b"; } ' + main('let s: State = {trace: ""}; console.log(text(s).substring(start(s), end(s))); console.log(s.trace); s.trace = ""; console.log(text(s).slice(start(s), end(s))); console.log(s.trace); s.trace = ""; console.log(text(s).split(separator(s)).join("|")); console.log(s.trace);'), 'bc\nrse\nbc\nrse\na|cdef\nrp\n'],
  'json-contextual-reconstruction': [main('let text: string = JSON.parse("\\\"abcdef\\\""); let csv: string = JSON.parse("\\\"a,b\\\""); console.log(text.substring(1, 4)); console.log(text.slice(-2)); console.log(csv.split(",").join("|")); console.log("abc".substring(JSON.parse("1"), JSON.parse("2"))); console.log("abc".split(JSON.parse("\\\"b\\\"")).join("|"));'), 'bcd\nef\na|b\nb\na|c\n'],
  'narrowed-receiver': ['function run(text: string | null, value: unknown): void { if (text !== null) console.log(text.slice(1)); if (typeof value === "string") console.log(value.substring(0, 2)); } ' + main('run("abc", "xyz");'), 'bc\nxy\n'],
  'parenthesized-direct-calls': [main('console.log(("abc".substring)(1)); console.log(("abc".slice)(-1)); console.log(("a,b".split)(",").join("|"));'), 'bc\nc\na|b\n'],
  'throw-order-stops-later-operands': ['class State { trace: string; } function receiver(s: State, fail: boolean): string { s.trace += "r"; if (fail) throw {name: "stop", message: "receiver"}; return "abc"; } function start(s: State): number { s.trace += "s"; throw {name: "stop", message: "start"}; } function end(s: State): number { s.trace += "e"; return 2; } function separator(s: State): string { s.trace += "p"; return ","; } ' + main('let s: State = {trace: ""}; try { receiver(s, false).substring(start(s), end(s)); } catch (e) { console.log(s.trace); } s.trace = ""; try { receiver(s, false).slice(start(s), end(s)); } catch (e) { console.log(s.trace); } s.trace = ""; try { receiver(s, true).split(separator(s)); } catch (e) { console.log(s.trace); }'), 'rs\nrs\nr\n'],
};
for (const method of ['substring', 'slice']) {
  for (const [label, args] of Object.entries({ zero: '', many: '0, 1, 2', undefined: '0, undefined', null: 'null', boolean: 'true', string: '"1"', array: '[]', unknown: 'value' })) {
    cases[`${method}-reject-${label}`] = [`function f(text: string, value: unknown): void { text.${method}(${args}); } ` + main(''), null];
  }
  cases[`${method}-detached`] = [`function f(text: string): void { let method = text.${method}; } ` + main(''), null];
}
for (const [label, args] of Object.entries({ zero: '', limit: '",", 2', undefined: 'undefined', null: 'null', number: '1', array: '[]' })) {
  cases[`split-reject-${label}`] = [`function f(text: string): void { text.split(${args}); } ` + main(''), null];
}
cases['split-detached'] = ['function f(text: string): void { let method = text.split; } ' + main(''), null];
cases['nullable-receiver'] = ['function f(text: string | null): void { text.substring(0); } ' + main(''), null];
cases['unknown-receiver'] = ['function f(text: unknown): void { text.split(","); } ' + main(''), null];
cases['number-receiver'] = [main('let n = 1; n.slice(0);'), null];
// Array.slice remains the separate array-family worker's scope; do not import it here.
cases['json-uncontextualized-receiver'] = [main('JSON.parse("1").substring(0);'), null];
cases['json-receiver-failure-first'] = [main('try { let text: string = JSON.parse("1"); console.log(text.substring(0)); } catch (e) { let error = e as Error; console.log(error.name); }'), 'E8001\n'];
cases['json-index-failure'] = [main('try { console.log("abc".slice(JSON.parse("\\\"bad\\\""))); } catch (e) { let error = e as Error; console.log(error.name); }'), 'E8001\n'];
cases['json-separator-failure'] = [main('try { console.log("abc".split(JSON.parse("1")).join("|")); } catch (e) { let error = e as Error; console.log(error.name); }'), 'E8001\n'];
test('extraction catalog payloads carry declared boundaries and reject malformed emission cells', () => {
  require('./host-loader.cjs');
  const { ModuleLowerer } = require('./src/semantic/module-lowerer.ets');
  const { compileProjectJson } = require('./src/project/compile.ets');
  const { DescNumber } = require('./src/semantic/ir/runtime-descriptor.ets');
  const { StdlibCallPayload } = require('./src/semantic/ir/kind-payload.ets');
  const original = ModuleLowerer.prototype.buildUnit;
  const descriptor = JSON.stringify({ languageVersion: '1.6', moduleRootText: 'src', outputRoot: 'out',
    modules: { main: main('let text = "abc"; text.substring(1); text.slice(0, 2); text.split(",");') },
    sourceFiles: { main: '/app/src/main.deal' }, externals: {} });
  const expected = {
    STRING_SUBSTRING: ['string', 'number', 'number', 'string'],
    STRING_SLICE: ['string', 'number', 'number', 'string'],
    STRING_SPLIT: ['string', 'string', '[string]'],
  };
  function compile(mutate) {
    ModuleLowerer.prototype.buildUnit = function (...args) {
      const unit = original.apply(this, args);
      for (const op of unit.ops.filter(op => op.payload instanceof StdlibCallPayload
          && Object.hasOwn(expected, op.payload.function.name))) {
        const parameters = unit.ops.filter(child => child.origin.parentOpId === op.opId
          && child.payload.kind?.name === 'STDLIB_PARAMETER');
        const returns = unit.ops.filter(child => child.origin.parentOpId === op.opId
          && child.payload.kind?.name === 'STDLIB_RETURN');
        assert.deepEqual([...parameters.map(child => child.payload.descriptor.canonicalSpecText()),
          op.resultType.canonicalSpecText()], expected[op.payload.function.name]);
        assert.equal(op.failurePolicy.name, 'NO_DEAL_FAILURE');
        assert.equal(returns.length, 1);
        assert.equal(returns[0].payload.input, op.result);
        assert.equal(returns[0].payload.descriptor.canonicalSpecText(), op.resultType.canonicalSpecText());
        assert.deepEqual(parameters.map(child => child.payload.input), op.payload.args);
        if (mutate && op.payload.function.name === 'STRING_SPLIT') mutate(op, parameters, returns);
      }
      return unit;
    };
    try { return JSON.parse(compileProjectJson(descriptor)); }
    finally { ModuleLowerer.prototype.buildUnit = original; }
  }
  assert.equal(compile().internalError, null);
  for (const [mutate, message] of [
    [(op) => { op.resultType = DescNumber.INSTANCE; }, /disagrees with its closed catalog signature/],
    [(op) => { op.payload.args.pop(); }, /disagrees with its closed catalog signature/],
    [(op, parameters) => { parameters[0].payload.input = op.payload.args[1]; }, /parameter cell disagrees with argument/],
    [(op, parameters, returns) => { returns[0].payload.input = op.payload.args[0]; }, /return cell disagrees with its closed catalog signature/],
  ]) {
    const report = compile(mutate);
    assert.equal(report.modules, null);
    assert.match(report.internalError, message);
  }
});

for (const [name, [source, stdout]] of Object.entries(cases)) {
  test('string extraction frozen JVM parity: ' + name, () => {
    const project = fs.mkdtempSync('/tmp/opencode/deal-string-extraction-');
    try {
      const entry = path.join(project, 'src/main.deal');
      const output = path.join(project, 'out');
      const diagnostics = path.join(project, 'diagnostics.json');
      fs.mkdirSync(path.dirname(entry), { recursive: true });
      fs.writeFileSync(entry, source);
      fs.writeFileSync(path.join(project, 'deal.json'), JSON.stringify({
        languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
      }));
      const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics];
      const jvm = invoke('java', ['-cp', classes, 'deal.Main', ...args]);
      assert.equal(jvm.status === 0, stdout !== null, name + ' JVM admission: ' + jvm.stderr);
      const expectedDiagnostics = fs.readFileSync(diagnostics, 'utf8');
      const expectedArtifacts = artifacts(output);
      let runtime;
      if (stdout !== null) {
        runtime = invoke(process.execPath, [path.join(output, 'main.js')]);
        assert.equal(runtime.status, 0, name + ' JVM runtime: ' + runtime.stderr);
        assert.equal(runtime.stdout, stdout, name + ' semantic result');
      }
      fs.rmSync(output, { recursive: true, force: true });
      fs.rmSync(diagnostics);
      const native = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
      assert.equal(native.status, jvm.status, name + ' compile status: ' + native.stderr);
      assert.equal(fs.readFileSync(diagnostics, 'utf8'), expectedDiagnostics, name + ' diagnostics bytes');
      assert.deepEqual(artifacts(output), expectedArtifacts, name + ' JS/map/runtime bytes');
      if (stdout !== null) assert.deepEqual(invoke(process.execPath, [path.join(output, 'main.js')]), runtime);
    } finally { fs.rmSync(project, { recursive: true, force: true }); }
  });
}
