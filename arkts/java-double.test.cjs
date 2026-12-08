const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
require('./host-loader.cjs');
const { JavaDouble } = require('./src/backend/java-double.ets');
const work = fs.mkdtempSync(path.join(os.tmpdir(), 'deal-java-double-'));
test.after(() => fs.rmSync(work, { recursive: true, force: true }));

// Read-only JDK conversion oracle: raw bits in, unmodified Double.toString out.
fs.writeFileSync(path.join(work, 'DoubleFormat.java'), `
import java.io.*;
public class DoubleFormat {
  public static void main(String[] args) throws Exception {
    var input = new BufferedReader(new InputStreamReader(System.in));
    for (String line; (line = input.readLine()) != null;) {
      System.out.println(Double.toString(Double.longBitsToDouble(Long.parseUnsignedLong(line, 16))));
    }
  }
}
`);
const javac = spawnSync('javac', ['-proc:none', '-d', work, path.join(work, 'DoubleFormat.java')],
  { encoding: 'utf8', timeout: 120000 });
assert.ifError(javac.error);
assert.equal(javac.status, 0, javac.stderr);

function check(values) {
  const bytes = Buffer.alloc(8);
  const bits = values.map(value => {
    bytes.writeDoubleBE(value);
    return bytes.toString('hex');
  });
  const expected = spawnSync('java', ['-cp', work, 'DoubleFormat'], {
    input: bits.join('\n') + '\n', encoding: 'utf8', timeout: 120000,
  });
  assert.ifError(expected.error);
  assert.equal(expected.status, 0, expected.stderr);
  const lines = expected.stdout.trimEnd().split('\n');
  assert.equal(lines.length, values.length);
  for (let index = 0; index < values.length; index++) {
    assert.equal(JavaDouble.toString(values[index]), lines[index], bits[index]);
  }
}

test('Java double selection includes signed zero, special values and shortest-decimal ties', () => {
  const positives = [0, Infinity, NaN, Number.MIN_VALUE, 2 * Number.MIN_VALUE,
    3 * Number.MIN_VALUE, 1e-323, 1e-320, 2.225073858507201e-308,
    2.2250738585072014e-308, Number.MAX_VALUE, 0.0001, 0.001, 9999999,
    10000000, 1e23, 1e21, 0.1, 1 / 3, 9007199254740991, 9007199254740992,
    9007199254740994, 1152921504606847200, 18446744073709552000,
    1.0000000000000002, 1.2345678901234567, 1000000000000000100];
  check([...positives, ...positives.map(value => -value)]);
});

test('Java double selection handles every binary exponent and adjacent significands', () => {
  const values = [];
  const bytes = Buffer.alloc(8);
  for (let exponent = 0; exponent < 2047; exponent++) {
    for (const fraction of [0n, 1n, 0xfffffffffffffn]) {
      bytes.writeBigUInt64BE((BigInt(exponent) << 52n) | fraction);
      values.push(bytes.readDoubleBE());
    }
  }
  check(values);
});

test('Java double selection matches deterministic random raw binary64 values', () => {
  const bytes = Buffer.alloc(8);
  const values = [];
  let state = 0x81234abf;
  for (let index = 0; index < 2048; index++) {
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    bytes.writeUInt32BE(state, 0);
    state = (Math.imul(state, 1664525) + 1013904223) >>> 0;
    bytes.writeUInt32BE(state, 4);
    values.push(bytes.readDoubleBE());
  }
  check(values);
});
