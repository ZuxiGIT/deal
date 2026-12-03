const assert = require('node:assert/strict');
const test = require('node:test');
require('./host-loader.cjs');
const { StrictManifestParser } = require('./src/project/manifest.ets');
const file = '/tmp/deal-manifest-test/deal.json';

const SOURCE_V15 = "{\"languageVersion\": \"1.5\", \"backend\": \"js\", \"moduleRoots\": [\"src\"]}\n";
const EXPECTED_V15 = "{\"context\":[{\"file\":0,\"start\":0,\"text\":\"{\\\"languageVersion\\\": \\\"1.5\\\", \\\"backend\\\": \\\"js\\\", \\\"moduleRoots\\\": [\\\"src\\\"]}\\n\"}],\"diagnostics\":[{\"actual\":\"1.5\",\"code\":\"E2010\",\"context\":0,\"evidence\":{\"path\":[{\"kind\":\"FIELD\",\"name\":\"languageVersion\"}]},\"expected\":\"1.6\",\"message\":\"deal.json: 'languageVersion' must be exactly \\\"1.6\\\", got: '1.5'\",\"operation\":\"manifest.validate\",\"range\":{\"at\":[1,21,1,26],\"file\":0,\"offset\":[20,25]},\"reason\":\"config.language-version\",\"responsibility\":\"CONFIGURATION_CONTRACT\",\"severity\":\"error\"}],\"files\":[{\"file\":\"/tmp/deal-manifest-test/deal.json\",\"revision\":\"2b34ff89be6f3c7a51093b06b217e1a927921c610dad8c33e350325003f86f63\",\"snapshot\":\"current\"}],\"status\":\"rejected\",\"version\":3}";

const SOURCE_UNCLOSED = "{\"languageVersion\":\"1.6\"";
const EXPECTED_UNCLOSED = "{\"context\":[{\"file\":0,\"start\":0,\"text\":\"{\\\"languageVersion\\\":\\\"1.6\\\"\"}],\"diagnostics\":[{\"code\":\"E2010\",\"context\":0,\"message\":\"deal.json: invalid JSON: unclosed object\",\"range\":{\"at\":[1,25,1,25],\"file\":0,\"offset\":[24,24]},\"responsibility\":\"CONFIGURATION_CONTRACT\",\"severity\":\"error\"}],\"files\":[{\"file\":\"/tmp/deal-manifest-test/deal.json\",\"revision\":\"cd1bddbb02c1ce2c40415bfaad1f302a97ffae044d3fe9e96610833e725e5839\",\"snapshot\":\"current\"}],\"status\":\"rejected\",\"version\":3}";

const SOURCE_DUPLICATE = "{\"languageVersion\":\"1.6\",\"languageVersion\":\"1.6\"}";
const EXPECTED_DUPLICATE = "{\"context\":[{\"file\":0,\"start\":0,\"text\":\"{\\\"languageVersion\\\":\\\"1.6\\\",\\\"languageVersion\\\":\\\"1.6\\\"}\"}],\"diagnostics\":[{\"actual\":\"languageVersion\",\"code\":\"E2010\",\"context\":0,\"expected\":\"unique decoded member key\",\"guidance\":[\"Choose the intended member value; no duplicate is silently preferred.\"],\"message\":\"deal.json: duplicate member 'languageVersion'\",\"notes\":[{\"message\":\"First member with this decoded key\",\"range\":{\"at\":[1,2,1,19],\"file\":0,\"offset\":[1,18]}}],\"operation\":\"manifest.parse\",\"range\":{\"at\":[1,26,1,43],\"file\":0,\"offset\":[25,42]},\"reason\":\"config.duplicate-member\",\"responsibility\":\"CONFIGURATION_CONTRACT\",\"severity\":\"error\"}],\"files\":[{\"file\":\"/tmp/deal-manifest-test/deal.json\",\"revision\":\"ef166e7d7b17cc4c16e8663d2550b881d9c89be0b56199099ca85aab213a6907\",\"snapshot\":\"current\"}],\"status\":\"rejected\",\"version\":3}";

const SOURCE_DUPLICATE_DECODED = "{\"languageVersion\":\"1.6\",\"\\u006canguageVersion\":\"1.6\"}";
const EXPECTED_DUPLICATE_DECODED = "{\"context\":[{\"file\":0,\"start\":0,\"text\":\"{\\\"languageVersion\\\":\\\"1.6\\\",\\\"\\\\u006canguageVersion\\\":\\\"1.6\\\"}\"}],\"diagnostics\":[{\"actual\":\"languageVersion\",\"code\":\"E2010\",\"context\":0,\"expected\":\"unique decoded member key\",\"guidance\":[\"Choose the intended member value; no duplicate is silently preferred.\"],\"message\":\"deal.json: duplicate member 'languageVersion'\",\"notes\":[{\"message\":\"First member with this decoded key\",\"range\":{\"at\":[1,2,1,19],\"file\":0,\"offset\":[1,18]}}],\"operation\":\"manifest.parse\",\"range\":{\"at\":[1,26,1,48],\"file\":0,\"offset\":[25,47]},\"reason\":\"config.duplicate-member\",\"responsibility\":\"CONFIGURATION_CONTRACT\",\"severity\":\"error\"}],\"files\":[{\"file\":\"/tmp/deal-manifest-test/deal.json\",\"revision\":\"7f9ce3279e9f3835decf02170c2dc4aea9c198908535e66c3863c6fddec79416\",\"snapshot\":\"current\"}],\"status\":\"rejected\",\"version\":3}";

const SOURCE_MISSING = "{\"backend\":\"js\"}";
const EXPECTED_MISSING = "{\"context\":[{\"file\":0,\"start\":0,\"text\":\"{\\\"backend\\\":\\\"js\\\"}\"}],\"diagnostics\":[{\"actual\":\"absent\",\"code\":\"E2010\",\"context\":0,\"evidence\":{\"path\":[{\"kind\":\"FIELD\",\"name\":\"languageVersion\"}]},\"expected\":\"string \\\"1.6\\\"\",\"message\":\"deal.json: missing required member 'languageVersion'\",\"operation\":\"manifest.validate\",\"range\":{\"at\":[1,1,1,17],\"file\":0,\"offset\":[0,16]},\"reason\":\"config.required-member\",\"responsibility\":\"CONFIGURATION_CONTRACT\",\"severity\":\"error\"}],\"files\":[{\"file\":\"/tmp/deal-manifest-test/deal.json\",\"revision\":\"aee22a70dcb36397d1c7280c249d63562785952cf1c622a7278dc93a86d4140c\",\"snapshot\":\"current\"}],\"status\":\"rejected\",\"version\":3}";

const SOURCE_WRONG_TYPE = "{\"languageVersion\":1}";
const EXPECTED_WRONG_TYPE = "{\"context\":[{\"file\":0,\"start\":0,\"text\":\"{\\\"languageVersion\\\":1}\"}],\"diagnostics\":[{\"actual\":\"1\",\"code\":\"E2010\",\"context\":0,\"evidence\":{\"path\":[{\"kind\":\"FIELD\",\"name\":\"languageVersion\"}]},\"expected\":\"string \\\"1.6\\\"\",\"message\":\"deal.json: 'languageVersion' must be the JSON string \\\"1.6\\\"\",\"operation\":\"manifest.validate\",\"range\":{\"at\":[1,20,1,21],\"file\":0,\"offset\":[19,20]},\"reason\":\"config.value-kind\",\"responsibility\":\"CONFIGURATION_CONTRACT\",\"severity\":\"error\"}],\"files\":[{\"file\":\"/tmp/deal-manifest-test/deal.json\",\"revision\":\"8bd1705e89fe59c5cddf77dcc67337e26aeed59f1bf4ad949097701403834ee8\",\"snapshot\":\"current\"}],\"status\":\"rejected\",\"version\":3}";

const SOURCE_WRONG_TYPE_NULL = "{\"languageVersion\":null}";
const EXPECTED_WRONG_TYPE_NULL = "{\"context\":[{\"file\":0,\"start\":0,\"text\":\"{\\\"languageVersion\\\":null}\"}],\"diagnostics\":[{\"actual\":\"null\",\"code\":\"E2010\",\"context\":0,\"evidence\":{\"path\":[{\"kind\":\"FIELD\",\"name\":\"languageVersion\"}]},\"expected\":\"string \\\"1.6\\\"\",\"message\":\"deal.json: 'languageVersion' must be the JSON string \\\"1.6\\\"\",\"operation\":\"manifest.validate\",\"range\":{\"at\":[1,20,1,24],\"file\":0,\"offset\":[19,23]},\"reason\":\"config.value-kind\",\"responsibility\":\"CONFIGURATION_CONTRACT\",\"severity\":\"error\"}],\"files\":[{\"file\":\"/tmp/deal-manifest-test/deal.json\",\"revision\":\"0936a34b369e725a212f274e2f1dccfd9a62e3be5338435d1daf50afd1ff1f74\",\"snapshot\":\"current\"}],\"status\":\"rejected\",\"version\":3}";

const SOURCE_ESCAPED_V15 = "{\"languageVersion\":\"\\u0031.5\"}";
const EXPECTED_ESCAPED_V15 = "{\"context\":[{\"file\":0,\"start\":0,\"text\":\"{\\\"languageVersion\\\":\\\"\\\\u0031.5\\\"}\"}],\"diagnostics\":[{\"actual\":\"1.5\",\"code\":\"E2010\",\"context\":0,\"evidence\":{\"path\":[{\"kind\":\"FIELD\",\"name\":\"languageVersion\"}]},\"expected\":\"1.6\",\"message\":\"deal.json: 'languageVersion' must be exactly \\\"1.6\\\", got: '1.5'\",\"operation\":\"manifest.validate\",\"range\":{\"at\":[1,20,1,30],\"file\":0,\"offset\":[19,29]},\"reason\":\"config.language-version\",\"responsibility\":\"CONFIGURATION_CONTRACT\",\"severity\":\"error\"}],\"files\":[{\"file\":\"/tmp/deal-manifest-test/deal.json\",\"revision\":\"463c071f127ea8c60ddd5d6c4f5e5b2b51947d82fea15872e3d296c753332707\",\"snapshot\":\"current\"}],\"status\":\"rejected\",\"version\":3}";

const SOURCE_UNKNOWN_MEMBER = "{\"languageVersion\":\"1.6\",\"permissions\":[]}";
const EXPECTED_UNKNOWN_MEMBER = "{\"context\":[{\"file\":0,\"start\":0,\"text\":\"{\\\"languageVersion\\\":\\\"1.6\\\",\\\"permissions\\\":[]}\"}],\"diagnostics\":[{\"code\":\"E2010\",\"context\":0,\"message\":\"deal.json: unknown member 'permissions'\",\"range\":{\"at\":[1,26,1,39],\"file\":0,\"offset\":[25,38]},\"responsibility\":\"CONFIGURATION_CONTRACT\",\"severity\":\"error\"}],\"files\":[{\"file\":\"/tmp/deal-manifest-test/deal.json\",\"revision\":\"1fc869160bca47150c4a97f0f22a963164b46d4d8675bfda1293835e1e8f0631\",\"snapshot\":\"current\"}],\"status\":\"rejected\",\"version\":3}";

const SOURCE_OPTIONAL_ABSENT = "{\"languageVersion\":\"1.6\"}";
const EXPECTED_OPTIONAL_ABSENT = "{\"diagnostics\":[],\"files\":[],\"status\":\"accepted\",\"version\":3}";

const SOURCE_ESCAPED_V16 = "{\"languageVersion\":\"\\u0031.6\"}";
const EXPECTED_ESCAPED_V16 = "{\"diagnostics\":[],\"files\":[],\"status\":\"accepted\",\"version\":3}";

function reject(source, expected) {
  const result = StrictManifestParser.parse(file, source);
  assert.equal(result.manifest, null);
  assert.equal(result.failure.code, 'E2010');
  assert.equal(result.toCompilerJson(), expected);
  return result;
}

test('v1.5 manifest is rejected with exact v3 code, facts, range and snapshot', () => {
  const result = reject(SOURCE_V15, EXPECTED_V15);
  assert.equal(result.failure.facts.reason, 'config.language-version');
  assert.equal(result.failure.facts.expected, '1.6');
  assert.equal(result.failure.facts.actual, '1.5');
  assert.equal(result.failure.range.startScalarOffset, 20);
  assert.equal(result.failure.range.endScalarOffset, 25);
  assert.equal(result.sourceRevision, result.failure.occurrence.sourceRevision);
});

test('malformed, duplicate and missing-member manifests retain exact raw reports', () => {
  reject(SOURCE_UNCLOSED, EXPECTED_UNCLOSED);
  reject(SOURCE_DUPLICATE, EXPECTED_DUPLICATE);
  reject(SOURCE_DUPLICATE_DECODED, EXPECTED_DUPLICATE_DECODED);
  reject(SOURCE_MISSING, EXPECTED_MISSING);
});

test('wrong-type and escaped languageVersion values retain exact raw reports', () => {
  reject(SOURCE_WRONG_TYPE, EXPECTED_WRONG_TYPE);
  reject(SOURCE_WRONG_TYPE_NULL, EXPECTED_WRONG_TYPE_NULL);
  reject(SOURCE_ESCAPED_V15, EXPECTED_ESCAPED_V15);
});

test('unknown member is rejected by the closed member set', () => {
  reject(SOURCE_UNKNOWN_MEMBER, EXPECTED_UNKNOWN_MEMBER);
});

test('v1.6 and absent optional configuration are accepted with pinned defaults', () => {
  for (const source of [SOURCE_OPTIONAL_ABSENT, SOURCE_ESCAPED_V16]) {
    const result = StrictManifestParser.parse(file, source);
    assert.equal(result.failure, null);
    assert.equal(result.toCompilerJson(), EXPECTED_OPTIONAL_ABSENT);
    const manifest = result.manifest;
    assert.equal(manifest.languageVersion, '1.6');
    assert.equal(manifest.backend, 'luajit');
    assert.equal(manifest.stdlib, '1.6');
    assert.deepEqual(manifest.moduleRoots, []);
    assert.equal(manifest.output, null);
    assert.equal(manifest.dependencies, null);
    assert.equal(manifest.externals.size, 0);
    assert.deepEqual(Array.from(manifest.ranges.keys()), ['languageVersion']);
  }
});

test('full manifest values, escapes and externals parse without filesystem access', () => {
  const source = '{"languageVersion":"1.6","moduleRoots":["\\u0073rc","\\uD83D\\uDE00"],"output":"build/out","backend":"jvm","stdlib":"1.6","dependencies":{"n":1e5},"externals":{"host/a":{"declaration":"bindings/a.d.deal"}}}';
  const result = StrictManifestParser.parse('/nonexistent/project/deal.json', source);
  assert.equal(result.failure, null);
  assert.equal(result.manifest.moduleRoots[0].value, 'src');
  assert.equal(result.manifest.moduleRoots[1].value, '😀');
  assert.equal(result.manifest.backend, 'jvm');
  assert.equal(result.manifest.output.value, 'build/out');
  assert.equal(result.manifest.externals.get('host/a').declaration.value, 'bindings/a.d.deal');
  assert.equal(result.manifest.dependencies.members.get('n').sourceText, '1e5');
});

test('batch validation reports every independent schema failure in canonical order', () => {
  const source = '{"languageVersion":"1.5","backend":"bad","moduleRoots":["/abs",1],"output":5,"stdlib":"2.0","dependencies":[],"externals":{"m":{"declaration":"a.deal"}}}';
  const result = StrictManifestParser.parseBatch(file, source);
  assert.equal(result.manifest, null);
  assert.equal(result.failures.length, 8);
  assert.deepEqual(result.failures.map(diagnostic => diagnostic.facts.reason), [
    'config.language-version', 'config.backend', 'config.relative-path', 'config.value-kind',
    'config.value-kind', 'config.stdlib-version', 'config.value-kind', 'config.declaration-suffix'
  ]);
  assert.match(result.toCompilerJson(), /"status":"rejected"/);
});
