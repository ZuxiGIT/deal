const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const { spawnSync } = require('node:child_process');
const { frozenJvmClasses } = require('./test-tools/frozen-jvm.cjs');

const classes = frozenJvmClasses();
const root = path.resolve(__dirname, '..');
function invoke(command, args) {
  const result = spawnSync(command, args, {
    cwd: root, encoding: 'utf8', timeout: 120000, maxBuffer: 64 * 1024 * 1024,
  });
  if (result.error) throw result.error;
  return { status: result.status, stdout: result.stdout, stderr: result.stderr };
}
function snapshot(directory) {
  if (!fs.existsSync(directory)) return {};
  return Object.fromEntries(fs.readdirSync(directory, { recursive: true }).filter(file =>
    fs.statSync(path.join(directory, file)).isFile()).sort().map(file =>
    [file, fs.readFileSync(path.join(directory, file))]));
}
function parity(t, source, accepted, stdout) {
  const directory = fs.mkdtempSync('/tmp/opencode/deal-readonly-integration-');
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  fs.mkdirSync(path.join(directory, 'src'));
  const entry = path.join(directory, 'src/main.deal');
  fs.writeFileSync(entry, source);
  fs.writeFileSync(path.join(directory, 'deal.json'), JSON.stringify({
    languageVersion: '1.6', backend: 'js', moduleRoots: ['src'],
  }));
  const output = path.join(directory, 'out');
  const diagnostics = path.join(directory, 'diagnostics.json');
  const args = ['compile', entry, '--backend', 'js', '--output', output, '--diagnostics-json', diagnostics];
  const jvm = invoke('java', ['-cp', classes, 'deal.Main', ...args]);
  assert.equal(jvm.status, accepted ? 0 : 1, 'frozen JVM acceptance: ' + jvm.stderr);
  const expectedDiagnostics = fs.readFileSync(diagnostics);
  const expectedArtifacts = snapshot(output);
  const runtime = accepted ? invoke(process.execPath, [path.join(output, 'main.js')]) : null;
  if (runtime) {
    assert.equal(runtime.status, 0, runtime.stderr);
    assert.equal(runtime.stdout, stdout, 'explicit interaction semantics');
  }
  fs.rmSync(output, { recursive: true, force: true });
  fs.rmSync(diagnostics);
  const actual = invoke(process.execPath, [path.join(__dirname, 'host-run.cjs'), ...args]);
  assert.equal(actual.status, jvm.status, actual.stderr);
  assert.deepEqual(fs.readFileSync(diagnostics), expectedDiagnostics, 'diagnostic bytes/metadata');
  assert.deepEqual(snapshot(output), expectedArtifacts, 'artifact/map/runtime bytes');
  const expectedReport = JSON.parse(expectedDiagnostics);
  if (expectedReport.diagnostics.some(diagnostic => diagnostic.code === 'E6005')) {
    require('./host-loader.cjs');
    const { projectInput } = require('./host-run.cjs');
    const { compileProjectJson, inspectProjectJson } = require('./src/project/compile.ets');
    const descriptor = JSON.stringify(projectInput(entry, output));
    const inspected = JSON.parse(inspectProjectJson(descriptor));
    assert.equal(inspected.diagnostics.status, 'accepted', 'checker must not reject the readonly join');
    assert.equal(inspected.internalError, null);
    const compiled = JSON.parse(compileProjectJson(descriptor));
    assert.deepEqual(compiled.diagnostics, expectedReport, 'project IR-boundary diagnostic projection');
    assert.equal(compiled.modules, null, 'failed IR admission cannot publish modules');
    assert.equal(compiled.internalError, null, 'contract failure is an E6005, not an internal error');
  }
  if (runtime) assert.deepEqual(invoke(process.execPath, [path.join(output, 'main.js')]), runtime);
}

test('mutable callback compounds coexist with readonly callback views and mutable filter results', t => {
  parity(t, `export function main(): void {
    let source: number[] = [10, 11, 12];
    let mutable: number[] = source.filter((value: number, index: number, all: number[]): boolean => {
      all[index] %= 5; return value > 10;
    });
    let view: readonly number[] = source;
    let kept: number[] = view.filter((value: number, index: number, all: readonly number[]): boolean => {
      return all[index] % 2 === 0;
    });
    kept[0] += 7;
    let found: number | undefined = view.find((value: number, index: number, all: readonly number[]): boolean => {
      return all[index] === 2;
    });
    console.log(String(mutable[0])); console.log(String(kept[0]));
    console.log(String(source[0])); if (found !== undefined) { console.log(String(found)); }
  }`, true, '11\n7\n0\n2\n');
});
test('readonly fields remain shallow for writable slot compounds and readonly array elements', t => {
  parity(t, `class Box { readonly values: number[]; readonly nested: readonly number[][]; }
  export function main(): void {
    let storage: number[] = [10]; let box: Box = {values: storage, nested: [storage]};
    box.values[0] %= 3; box.nested[0][0] += 4;
    console.log(String(box.values[0]));
  }`, true, '5\n');
});
test('readonly join preserves frozen ARRAY_JOIN IR-boundary rejection', t => {
  parity(t, `export function main(): void {
    let words: readonly string[] = [" a ".trim(), "b"];
    let selected: string[] = words.filter((word): boolean => word !== "b");
    selected[0] += "!"; console.log(words.join(";")); console.log(selected.join(";"));
  }`, false);
});
test('reassignment retains declared readonly authority in inferred callback receiver parameters', t => {
  parity(t, `export function main(): void {
    let source: number[] = [2, 3]; let view: readonly unknown[] | null = null; view = source;
    let result: unknown | undefined = view.find((value, index, all): boolean => all.length === 2);
    if (result !== undefined) { console.log(String(result as number)); }
  }`, true, '2\n');
});
test('readonly typed-record array callbacks retain writable element storage and mutable filter outputs', t => {
  parity(t, `export function main(): void {
    let source: Record<string, string>[] = [{name: "first"}, {name: "second"}];
    let view: readonly Record<string, string>[] = source;
    let selected: Record<string, string>[] = view.filter((value, index, all): boolean => {
      value.name = "changed"; return all.length === 2;
    });
    selected.push({name: "third"});
    let row = source[0]; if (row.name !== undefined) { console.log(row.name); }
    console.log(String(view.length)); console.log(String(selected.length));
  }`, true, 'changed\n2\n3\n');
});
test('readonly typed-record fields remain shallow and preserve guarded value reads', t => {
  parity(t, `class State { readonly labels: Record<string, string>; }
  export function main(): void {
    let state: State = {labels: {name: "initial"}};
    state.labels.name = "changed"; let labels = state.labels;
    if (labels.name !== undefined) { console.log(labels.name); }
  }`, true, 'changed\n');
});
test('readonly typed-record field replacement rejects with declaration evidence', t => {
  parity(t, `class State { readonly labels: Record<string, string>; }
  export function main(): void {
    let state: State = {labels: {name: "initial"}}; state.labels = {name: "replacement"};
  }`, false);
});
test('typed-record Object.keys readonly view retains frozen join IR rejection', t => {
  parity(t, `export function main(): void {
    let labels: Record<string, string> = {name: "value"};
    let keys: readonly string[] = Object.keys(labels); console.log(keys.join(";"));
  }`, false);
});
test('coalescing readonly array context retains callback authority and fresh filter results', t => {
  parity(t, `function choose(input: number[] | null): void {
    let view: readonly number[] = input ?? [4, 5];
    let selected: number[] = view.filter((value, index, all): boolean => all[index] % 2 === 0);
    selected[0] += 1; console.log(String(view[0])); console.log(String(selected[0]));
  }
  export function main(): void { choose(null); choose([8]); }`, true, '4\n5\n8\n9\n');
});
test('coalescing readonly declaration cannot regain mutable index authority', t => {
  parity(t, `function choose(input: number[] | null): void {
    let view: readonly number[] = input ?? [4]; view[0] %= 2;
  } export function main(): void {}`, false);
});
test('coalescing nullable readonly arms preserve right nullish members', t => {
  parity(t, `function choose(input: readonly number[] | null, fallback: number[] | undefined): void {
    let view: readonly number[] | undefined = input ?? fallback;
    if (view !== undefined) { console.log(String(view[0])); }
  } export function main(): void { choose(null, [4]); choose([8], undefined); }`, true, '4\n8\n');
});
test('coalescing typed-record fallback inherits the declared value contract', t => {
  parity(t, `function choose(input: Record<string, string> | null): void {
    let labels = input ?? {name: "fallback"}; let value: string = labels.name ?? "absent";
    console.log(value);
  } export function main(): void { choose(null); choose({name: "present"}); }`, true, 'fallback\npresent\n');
});
test('coalescing pure fallback preserves established typed-record key refinement', t => {
  parity(t, `export function main(): void {
    let labels: Record<string, string> = {name: "present"}; let key = "name";
    if (labels[key] !== undefined) {
      let value = labels[key] ?? "fallback"; let retained: string = labels[key];
      console.log(value); console.log(retained);
    }
  }`, true, 'present\npresent\n');
});
test('coalescing fallback call invalidates property refinement even when fallback is skipped', t => {
  parity(t, `function fallback(): string { return "fallback"; }
  export function main(): void {
    let labels: Record<string, string> = {name: "present"};
    if (labels.name !== undefined) { let value = labels.name ?? fallback(); console.log(labels.name); }
  }`, false);
});
test('coalescing fallback key assignment cannot leak a branch refinement', t => {
  parity(t, `export function main(): void {
    let labels: Record<string, string> = {name: "present"}; let key = "name";
    if (labels[key] !== undefined) { let value = labels[key] ?? (key = "missing"); console.log(labels[key]); }
  }`, false);
});
test('C-style loops combine delayed readonly Record storage coalescing and callback selection', t => {
  parity(t, `export function main(): void {
    let rows: readonly Record<string, string>[]; let input: Record<string, string>[] | null = null;
    rows = input ?? [{name: "first"}, {name: "second"}]; let result = "";
    for (let index = 0; index < rows.length; index += 1) {
      let row: Record<string, string>; row = rows[index];
      let value = row.name ?? "missing"; result += value;
      if (index === 0) { continue; } break;
    }
    let selected = rows.filter((row): boolean => row.name !== undefined);
    console.log(result); console.log(String(selected.length));
  }`, true, 'firstsecond\n2\n');
});
test('delayed class and Record first writes preserve optional property storage', t => {
  parity(t, `class Item { value?: string; }
  export function main(): void {
    let item: Item; let labels: Record<string, string>;
    for (;;) { item = {value: "ready"}; labels = {name: "label"}; break; }
    let left = item.value ?? "missing"; let right = labels.name ?? "missing";
    console.log(left); console.log(right);
  }`, true, 'ready\nlabel\n');
});
test('for update still rejects unassigned compound old value after continue join', t => {
  parity(t, `export function main(): void {
    let text: string; let labels: Record<string, string> = {name: "ready"};
    for (let index = 0; index < 1; text += labels.name ?? "fallback") {
      if (index === 0) { index += 1; continue; } text = "assigned";
    }
  }`, false);
});
test('for readonly first write cannot restore outer index mutation authority', t => {
  parity(t, `export function main(): void {
    let rows: readonly number[]; for (;;) { rows = [4]; break; } rows[0] += 1;
  }`, false);
});
test('coalescing fallback cannot definitely assign a skipped delayed binding', t => {
  parity(t, `export function main(): void {
    let labels: Record<string, string>; let input: Record<string, string> | null = {name: "left"};
    let chosen = input ?? (labels = {name: "fallback"}); let value = labels.name ?? "absent";
  }`, false);
});
test('loop property guards retain storage refinements before effectful calls', t => {
  parity(t, `export function main(): void {
    let labels: Record<string, string>; labels = {name: "ready"}; let text = "";
    for (let index = 0; index < 1; index += 1) {
      if (labels.name !== undefined) { let value: string = labels.name; text += value; }
    }
    console.log(text);
  }`, true, 'ready\n');
});
test('unbraced if loop controls preserve C-style update and nearest else', t => {
  parity(t, `export function main(): void {
    let total = 0;
    for (let index = 0; index < 5; index += 1) {
      if (index === 0) continue;
      if (index < 4) if (index === 2) continue; else total += index; else break;
    }
    console.log(String(total));
  }`, true, '4\n');
});
test('unbraced branches definitely assign readonly nullable coalescing storage', t => {
  parity(t, `function choose(flag: boolean, input: number[] | null): void {
    let rows: readonly number[];
    if (flag) rows = input ?? [4]; else rows = [8];
    let selected = rows.find((value): boolean => value > 0);
    console.log(String(selected ?? 0));
  } export function main(): void { choose(true, null); choose(false, null); }`, true, '4\n8\n');
});
test('unbraced Record guard assignment retains storage refinement and delayed identity', t => {
  parity(t, `export function main(): void {
    let labels: Record<string, string>; labels = {name: "ready"}; let text: string;
    if (labels.name !== undefined) text = labels.name; else text = "missing";
    console.log(text);
  }`, true, 'ready\n');
});
test('unbraced nearest else cannot definitely assign the outer missing path', t => {
  parity(t, `function choose(first: boolean, second: boolean): void {
    let text: string; if (first) if (second) text = "yes"; else text = "no";
    console.log(text);
  } export function main(): void {}`, false);
});
test('unbraced readonly assignment branches cannot regain mutation authority', t => {
  parity(t, `export function main(): void {
    let rows: readonly number[]; if (true) rows = [1]; else rows = [2]; rows[0] += 1;
  }`, false);
});
test('unbraced C-style body joins delayed assignments before break', t => {
  parity(t, `export function main(): void {
    let value: string; for (;;) if (true) { value = "assigned"; break; } else { value = "other"; break; }
    console.log(value);
  }`, true, 'assigned\n');
});
test('hex C-style counters and compounds preserve delayed readonly coalescing storage', t => {
  parity(t, `export function main(): void {
    let rows: readonly number[]; let input: number[] | null = null; rows = input ?? [0x10, 0x20, 0x30];
    let total = 0x0;
    for (let index = 0x0; index < 0x3; index += 0x1) {
      if (index === 0x1) continue; total += rows[index] % 0x11;
    }
    console.log(String(total)); console.log(String(0x2000));
  }`, true, '30\n8192\n');
});
test('hex computed numeric array keys retain writable address order and readonly authority', t => {
  parity(t, `export function main(): void {
    let values: number[]; values = [0x10, 0x20]; let key = 0x0;
    values[key += 0x1] %= 0x7; console.log(String(values[0x1]));
    let view: readonly number[] = values; console.log(String(view[0x1]));
  }`, true, '4\n4\n');
});
test('hex numeric data stays explicit at the Record string-key boundary', t => {
  parity(t, `export function main(): void {
    let labels: Record<string, string>; labels = {[String(0x2000)]: "ready"};
    let key = String(0x2000); let selected = labels[key] ?? "missing"; console.log(selected);
  }`, true, 'ready\n');
});
test('hex dynamic Record key does not bypass string-key contract', t => {
  parity(t, `export function main(): void {
    let labels: Record<string, string> = {}; let key = 0x2000; labels[key] = "bad";
  }`, false);
});
test('hex readonly coalescing view cannot gain compound write authority', t => {
  parity(t, `export function main(): void {
    let input: number[] | null = null; let view: readonly number[] = input ?? [0x2000]; view[0x0] += 0x1;
  }`, false);
});
test('hex generated numeric constants retain Java decimal selection in callback and branch lowering', t => {
  parity(t, `export function main(): void {
    let values: readonly number[] = [0x1000000000000081, 0xffffffffffffffff];
    let result = values.find((value): boolean => value > 0x2000) ?? 0x1;
    if (result > 0x2000) console.log(String(result)); else console.log(String(0x0));
    console.log(String(10000000)); console.log(String(5e-324));
  }`, true, '1152921504606847200\n10000000\n5e-324\n');
});
test('namespace algorithms preserve readonly coalescing arrays and hex loop bounds', t => {
  parity(t, `export function main(): void {
    let input: number[] | null = null; let values: readonly number[] = input ?? [0x4, 0x9, 0x10];
    let total = 0;
    for (let index = 0; index < Math.min(values.length, 0x2); index += 1)
      total += Math.sqrt(values[index]);
    if (Array.isArray(values)) console.log(String(Math.round(total))); else console.log("not array");
    console.log(String(Math.max(Math.abs(-0x2000), Math.pow(0x2, 0x3))));
  }`, true, '5\n8192\n');
});
test('Array.isArray observes JSON Record values without retagging their storage', t => {
  parity(t, `export function main(): void {
    let data: Record<string, unknown> = JSON.parse('{"items":[1,2],"name":"text"}');
    if (Array.isArray(data.items)) console.log("array"); else console.log("not array");
    if (Array.isArray(data.name)) console.log("wrong"); else console.log("text");
    console.log(JSON.stringify(data) as string);
  }`, true, 'array\ntext\n{"items":[1,2],"name":"text"}\n');
});
test('Array.isArray does not fabricate a Record-value refinement', t => {
  parity(t, `export function main(): void {
    let data: Record<string, unknown> = {items: [1]};
    if (Array.isArray(data.items)) { let count = data.items.length; }
  }`, false);
});
test('Math nullable calls require explicit coalescing before numeric admission', t => {
  parity(t, `function absent(): number | null { return null; }
  export function main(): void {
    console.log(String(Math.ceil(absent() ?? 1.5)));
    console.log(String(Math.floor(absent() ?? -1.5)));
  }`, true, '2\n-2\n');
});
test('Math nullable argument is not implicitly unwrapped', t => {
  parity(t, `function absent(): number | null { return null; }
  export function main(): void { Math.abs(absent()); }`, false);
});
test('Math binary arguments evaluate once left to right with coalescing fallback', t => {
  parity(t, `export function main(): void {
    let trace = "";
    const left = (): number | null => { trace += "l"; return null; };
    const fallback = (): number => { trace += "f"; return 0x3; };
    const right = (): number => { trace += "r"; return 0x2; };
    console.log(String(Math.pow(left() ?? fallback(), right()))); console.log(trace);
  }`, true, '9\nlfr\n');
});
test('namespace emission retains inherited JSON and string catalog contracts', t => {
  parity(t, `export function main(): void {
    let labels: Record<string, string> = {value: " x ".trim()};
    let keys: string[] = Object.keys(labels); console.log(keys.join(";"));
    console.log(JSON.stringify(labels) as string); console.log(String(Math.max(10000000, 0x2000)));
  }`, true, 'value\n{"value":"x"}\n10000000\n');
});
test('string predicates combine readonly callbacks nullable coalescing and Math hex positions', t => {
  parity(t, `export function main(): void {
    let input: string[] | null = null; let values: readonly string[] = input ?? ["alpha", "beta", "alphabet"];
    let selected = values.filter((value): boolean => value.startsWith("alpha", Math.max(0x0, -0x1)));
    console.log(selected.join(";"));
    let found = values.find((value): boolean => value.endsWith("ta", Math.min(value.length, 0x4))) ?? "missing";
    if (found.includes("et", 0x1)) console.log(found);
  }`, true, 'alpha;alphabet\nbeta\n');
});
test('string Record refinement and JSON arguments retain declared predicate contracts', t => {
  parity(t, `export function main(): void {
    let labels: Record<string, string> = {name: "alpha"};
    if (labels.name !== undefined) {
      let text: string = labels.name;
      if (text.startsWith(JSON.parse('"al"'), JSON.parse('0'))) console.log("prefix");
      if (text.endsWith("ha") && text.includes("ph", Math.floor(1.9))) console.log("match");
    }
  }`, true, 'prefix\nmatch\n');
});
test('nullable string receiver requires chosen coalescing fallback before predicates', t => {
  parity(t, `function choose(value: string | null): void {
    if ((value ?? "fallback").includes("back")) console.log("fallback");
    else console.log("present");
  } export function main(): void { choose(null); choose("other"); }`, true, 'fallback\npresent\n');
});
test('string predicate receiver search and namespace-position evaluate once in order', t => {
  parity(t, `export function main(): void {
    let trace = "";
    const receiver = (): string => { trace += "r"; return "abc"; };
    const search = (): string => { trace += "s"; return "b"; };
    const position = (): number => { trace += "p"; return 0x1; };
    if (receiver().startsWith(search(), Math.max(position(), 0x0))) console.log(trace);
  }`, true, 'rsp\n');
});
test('same-spelled ordinary string-predicate fields remain callable values', t => {
  parity(t, `class Actions { includes: (search: string, position: number) => boolean; }
  export function main(): void {
    let actions: Actions = {includes: (search: string, position: number): boolean => search === "x" && position === 0x2};
    let callback = actions.includes; if (callback("x", 0x2)) console.log("ordinary");
  }`, true, 'ordinary\n');
});
test('string receiver intrinsic extraction remains rejected alongside ordinary callable fields', t => {
  parity(t, `export function main(): void { let text = "abc"; let callback = text.includes; }`, false);
});
test('array family map combines readonly Record views coalescing string predicates and Math hex positions', t => {
  parity(t, `export function main(): void {
    let input: Record<string, string>[] | null = null;
    let rows: readonly Record<string, string>[] = input ?? [{name: "alpha"}, {name: "beta"}];
    let names = rows.map((row, index, all): string => {
      let text = row.name ?? "missing";
      if (text.startsWith("a", Math.max(0x0, -0x1))) return text;
      return (all[index].name ?? "missing") + "!";
    });
    names.push("last"); console.log(names.join(";")); console.log(String(rows.length));
    if (names.some((text): boolean => text.includes("et", 0x1))) console.log("some");
    if (names.every((text): boolean => text.endsWith("t") || text.length >= Math.floor(0x4))) console.log("every");
    console.log(String(names.findIndex((text): boolean => text.startsWith("b"))));
  }`, true, 'alpha;beta!;last\n2\nsome\nevery\n1\n');
});
test('array family callbacks preserve C-style loop captures and hex numeric emission', t => {
  parity(t, `export function main(): void {
    let callbacks: (() => number)[] = [];
    for (let index = 0x0; index < Math.min(0x3, 0x4); index += 1)
      callbacks.push((): number => index);
    let values = callbacks.map((callback): number => Math.pow(0x2, callback()));
    let rendered = values.map((value): string => String(value + 10000000));
    console.log(rendered.join(";"));
    console.log(String(values.findIndex((value): boolean => value === 0x4)));
  }`, true, '10000001;10000002;10000004\n2\n');
});
test('array family captured mapper adaptations coexist with string predicates and live elements', t => {
  parity(t, `export function main(): void {
    let source = ["alpha", "beta"]; let trace = "";
    let mapper: (value: string, index: number, all: string[]) => string =
      (value, index, all): string => {
        trace += String(index); mapper = (): string => "replacement";
        if (value.startsWith("a")) { all[0x1] = "gamma"; all.push("tail"); }
        return all[index];
      };
    let result = source.map(mapper); console.log(result.join(";")); console.log(trace);
    console.log(String(source.length)); console.log(mapper("ignored", 0x0, source));
  }`, true, 'alpha;gamma\n01\n3\nreplacement\n');
});
test('array family boolean predicates keep short circuits and nullable fallback laziness', t => {
  parity(t, `export function main(): void {
    let input: string[] | null = null; let words: readonly string[] = input ?? ["alpha", "beta", "gamma"];
    let trace = "";
    if (words.some((word, index): boolean => { trace += String(index); return word.includes("et"); })) console.log(trace);
    trace = "";
    if (!words.every((word, index): boolean => { trace += String(index); return word.startsWith("a"); })) console.log(trace);
    let selected = words.findIndex((word): boolean => word.endsWith("ma", Math.min(word.length, 0x5)));
    console.log(String(selected));
  }`, true, '01\n01\n2\n');
});
test('array family explicit void map result stays rejected with inherited predicate selection', t => {
  parity(t, `export function main(): void {
    let source: readonly string[] = ["alpha"];
    source.map((word): void => { if (word.startsWith("a", Math.floor(0.5))) console.log(word); });
  }`, false);
});
test('array family coalesced readonly callback cannot recover mutable storage authority', t => {
  parity(t, `export function main(): void {
    let input: string[] | null = null; let words: readonly string[] = input ?? ["alpha"];
    words.map((word, index, all): string => {
      if (word.includes("a")) all[index] = "changed"; return word;
    });
  }`, false);
});
test('extraction integration split feeds readonly map and all predicate families with Math hex bounds', t => {
  parity(t, `export function main(): void {
    let input: string | null = null; let words: readonly string[] = (input ?? "alpha,beta,gamma").split(",");
    let heads = words.map((word): string => word.substring(0x0, Math.min(0x2, word.length)));
    heads.push("zz"); console.log(heads.join(";"));
    if (heads.some((word): boolean => word.startsWith("be"))) console.log("some");
    if (heads.every((word): boolean => word.slice(-0x1).length === 0x1)) console.log("every");
    console.log(String(heads.findIndex((word): boolean => word.includes("ga", Math.floor(0.5)))));
  }`, true, 'al;be;ga;zz\nsome\nevery\n2\n');
});
test('extraction integration Record guards and C-style captures preserve computed keys', t => {
  parity(t, `export function main(): void {
    let labels: Record<string, string> = {name: "alpha,beta"}; let key = "name".substring(0x0);
    let callbacks: (() => string)[] = [];
    if (labels[key] !== undefined) {
      let text = labels[key]; let parts: readonly string[] = text.split(",");
      for (let index = 0x0; index < Math.min(parts.length, 0x2); index += 1)
        callbacks.push((): string => parts[index].slice(0x1));
    }
    let output = callbacks.map((callback): string => callback()); console.log(output.join(";"));
  }`, true, 'lpha;eta\n');
});
test('extraction integration argument failures preserve evaluation order inside map callbacks', t => {
  parity(t, `export function main(): void {
    let trace = "";
    const receiver = (): string => { trace += "r"; return "abcdef"; };
    const start = (): number => { trace += "s"; return Math.max(0x1, 0x0); };
    const end = (): number => { trace += "e"; throw {name: "STOP", message: "end"}; };
    try { [0x0, 0x1].map((value): string => receiver().substring(start(), end())); }
    catch (failure) { let error = failure as Error; console.log(error.message); }
    console.log(trace); trace = "";
    const separator = (): string => { trace += "p"; return JSON.parse("1"); };
    try { receiver().split(separator()); }
    catch (failure) { let error = failure as Error; console.log(error.name); }
    console.log(trace);
  }`, true, 'end\nrse\nE8001\nrp\n');
});
test('extraction integration selected Record key mutation invalidates a prior property guard', t => {
  parity(t, `export function main(): void {
    let labels: Record<string, string> = {name: "alpha"}; let key = "name";
    if (labels[key] !== undefined) {
      key = "other".substring(Math.floor(0.5)); labels[key].split(",");
    }
  }`, false);
});
test('extraction integration split readonly contexts cannot grant mutable callback authority', t => {
  parity(t, `export function main(): void {
    let nullable: string[] | null = null; let parts: readonly string[] = nullable ?? "alpha,beta".split(",");
    parts.map((word, index, all): string => { all[index] = word.substring(0x1); return word; });
  }`, false);
});
test('extraction integration contextual JSON indexes and separators retain checked contracts', t => {
  parity(t, `export function main(): void {
    let labels: Record<string, string> = {csv: "alpha,beta"};
    let words = (labels.csv ?? "fallback").split(JSON.parse('\",\"'));
    let output = words.map((word): string => word.slice(Math.floor(JSON.parse("1")), JSON.parse("4")));
    console.log(output.join(";")); console.log(JSON.stringify(output) as string);
    if (Array.isArray(output)) console.log("array");
  }`, true, 'lph;eta\n["lph","eta"]\narray\n');
});
test('search case integration split map preserves readonly Record guards and nullable fallback', t => {
  parity(t, `export function main(): void {
    let input: Record<string, string>[] | null = null;
    let rows: readonly Record<string, string>[] = input ?? [{name: "Alpha,BETA"}, {name: "Gamma"}];
    let names = rows.map((row): string => {
      if (row.name !== undefined) return row.name.toLowerCase(); return "missing";
    });
    let parts: readonly string[] = names.join(",").split(",");
    let upper = parts.map((word): string => word.toUpperCase()); console.log(upper.join(";"));
    console.log(String(parts.findIndex((word): boolean => word.indexOf("et", Math.max(0x0, 0x1)) >= 0)));
    if (parts.some((word): boolean => word.lastIndexOf("a", Math.min(word.length, 0x5)) >= 0)) console.log("some");
    if (parts.every((word): boolean => word.toUpperCase().length > 0)) console.log("every");
  }`, true, 'ALPHA;BETA;GAMMA\n1\nsome\nevery\n');
});
test('search case integration delayed readonly bindings and C-style captures preserve positions', t => {
  parity(t, `function reject(): never { throw {name: "STOP", message: "missing"}; }
  function read(input: string | null): string {
    let words: readonly string[]; if (input === null) reject(); else words = input.split(",");
    let callbacks: (() => number)[] = [];
    for (let index = 0x0; index < Math.min(words.length, 0x2); index += 1)
      callbacks.push((): number => words[index].toLowerCase().lastIndexOf("a", Math.max(index, 0x4)));
    return callbacks.map((callback): string => String(callback())).join(";");
  } export function main(): void { console.log(read("Alpha,BETA")); }`, true, '4;3\n');
});
test('search case integration pinned Unicode conversion survives readonly callback and hex search', t => {
  parity(t, `export function main(): void {
    let words: readonly string[] = "İ,ß,ΟΣ".split(",");
    let lower = words.map((word): string => word.toLowerCase());
    let upper = words.map((word): string => word.toUpperCase());
    console.log(lower.join(";")); console.log(upper.join(";"));
    console.log(String(upper[0x1].indexOf("S", 0x1))); console.log(String(lower[0x2].lastIndexOf("ς")));
  }`, true, 'i̇;ß;ος\nİ;SS;ΟΣ\n1\n1\n');
});
test('search case integration snapshots receiver and arguments before later closure mutation', t => {
  parity(t, `export function main(): void {
    let text = "AbcAbc"; let needle = "b"; let trace = "";
    const receiver = (): string => { trace += "r"; return text; };
    const search = (): string => { trace += "s"; text = "changed"; return needle; };
    const position = (): number => { trace += "p"; needle = "changed"; return Math.max(0x1, 0x2); };
    console.log(String(receiver().indexOf(search(), position()))); console.log(trace);
    text = "AbcAbc"; needle = "b"; trace = "";
    console.log(String(receiver().lastIndexOf(search(), position()))); console.log(trace);
  }`, true, '4\nrsp\n1\nrsp\n');
});
test('search case integration does not widen unknown Record data to string receivers', t => {
  parity(t, `export function main(): void {
    let row: Record<string, unknown> = {name: "Alpha"};
    if (row.name !== undefined) row.name.toLowerCase();
  }`, false);
});
test('search case integration keeps numeric search results distinct from string mapper contracts', t => {
  parity(t, `export function main(): void {
    let input: string[] | null = null; let words: readonly string[] = input ?? "Alpha,Beta".split(",");
    let result: string[] = words.map((word): number => word.toLowerCase().indexOf("a", Math.floor(0.5)));
  }`, false);
});
test('copy search integration composes Array.from map case split and readonly slices with hex bounds', t => {
  parity(t, `export function main(): void {
    let input: string[] | null = null; let words: readonly string[] = input ?? "Alpha,Beta,Gamma".split(",");
    let normalized = Array.from(words, (word): string => word.toLowerCase());
    let copy = normalized.slice(0x1, Math.min(0x3, normalized.length)).concat(words.slice(0x0, 0x1));
    copy.push("last"); console.log(copy.map((word): string => word.toUpperCase()).join(";"));
    if (copy.includes("beta", Math.floor(0.5))) console.log("found");
    console.log(String(copy.indexOf("Alpha", 0x1))); console.log(String(words.length));
  }`, true, 'BETA;GAMMA;ALPHA;LAST\nfound\n2\n3\n');
});
test('copy search integration guarded Record keys preserve shallow element identities and fresh outer mutation', t => {
  parity(t, `export function main(): void {
    let row: Record<string, string> = {name: "Alpha"}; let source: readonly Record<string, string>[] = [row];
    let copied = Array.from(source, (value): Record<string, string> => value).slice().concat(source);
    copied.push({name: "Last"}); let key = "NAME".toLowerCase();
    let selected = copied[0x0]; if (selected[key] !== undefined) console.log(selected[key].substring(0x1));
    selected.name = "Changed"; if (row.name !== undefined) console.log(row.name);
    if (copied.includes(row)) console.log("identity"); console.log(String(copied.indexOf(row)));
  }`, true, 'lpha\nChanged\nidentity\n0\n');
});
test('copy search integration receiver snapshots survive effectful bounds and concat arguments', t => {
  parity(t, `export function main(): void {
    let source = Array.from("Alpha,Beta".split(","), (word): string => word.toLowerCase()); let trace = "";
    const bound = (): number => { trace += "b"; source = ["changed"]; return Math.max(0x1, 0x0); };
    let sliced = source.slice(bound()); console.log(sliced.join(";")); console.log(trace);
    source = ["alpha", "beta"];
    const other = (): string[] => { trace += "o"; source = ["last"]; return source; };
    let joined = source.concat(other()); console.log(joined.join(";")); console.log(trace);
    let needle = "beta"; source = ["alpha", "beta"];
    const position = (): number => { trace += "p"; source = ["changed"]; needle = "changed"; return 0x0; };
    console.log(String(source.indexOf(needle, position()))); console.log(trace);
  }`, true, 'beta\nb\nalpha;beta;last\nbo\n1\nbop\n');
});
test('copy search integration readonly concat element invariance does not widen Record storage', t => {
  parity(t, `export function main(): void {
    let source: readonly Record<string, string>[] = [{name: "Alpha"}];
    let other: readonly Record<string, unknown>[] = [{name: "Beta"}];
    Array.from(source, (row): Record<string, string> => row).slice().concat(other);
  }`, false);
});
for (const operator of ['+=', '-=', '*=', '/=', '%=']) {
  test('readonly array rejects compound ' + operator + ' with frozen diagnostic bytes', t => {
    parity(t, `export function main(): void {
      let source: number[] = [10]; let view: readonly number[] = source;
      view[0] ${operator} 2;
    }`, false);
  });
}
for (const [type, initial, operator, value] of [
  ['number', '10', '%=', '3'], ['string', '"a"', '+=', '"b"'],
]) {
  test('readonly ' + type + ' field rejects compound with frozen diagnostic bytes', t => {
    parity(t, `class Box { readonly value: ${type}; }
    export function main(): void { let box: Box = {value: ${initial}}; box.value ${operator} ${value}; }`, false);
  });
}
for (const method of ['find', 'filter']) {
  test(method + ' rejects mutable callback array annotation on readonly receiver', t => {
    parity(t, `export function main(): void {
      let source: number[] = [1]; let view: readonly number[] = source;
      view.${method}((value: number, index: number, all: number[]): boolean => true);
    }`, false);
  });
  test(method + ' contextual callback cannot recover write authority after readonly reassignment', t => {
    parity(t, `export function main(): void {
      let source: number[] = [1]; let view: readonly number[] | null = null; view = source;
      view.${method}((value, index, all): boolean => { all[index] += 1; return true; });
    }`, false);
  });
}
