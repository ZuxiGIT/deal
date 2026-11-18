// CanonicalJson — port of deal.semantic.ir.CanonicalJson: the closed canonical
// JSON value family, the canonical serializer (sorted object keys, IEEE-754
// hex floats), the parser, and SHA-256 digests. numberHex reproduces the Java
// Double.toHexString spelling exactly via exact binary scaling.

export abstract class CanonicalValue {
}

export class CanonicalNull extends CanonicalValue {
  static readonly INSTANCE: CanonicalNull = new CanonicalNull();
}

export class CanonicalBool extends CanonicalValue {
  readonly value: boolean;

  constructor(value: boolean) {
    super();
    this.value = value;
  }
}

export class CanonicalInt extends CanonicalValue {
  readonly value: number;

  constructor(value: number) {
    super();
    this.value = value;
  }
}

export class CanonicalNum extends CanonicalValue {
  readonly value: number;

  constructor(value: number) {
    super();
    this.value = value;
  }
}

export class CanonicalStr extends CanonicalValue {
  readonly value: string;

  constructor(value: string) {
    super();
    if (value === null) {
      throw new Error('value must not be null');
    }
    CanonicalJson.requireUnicodeScalars(value);
    this.value = value;
  }
}

export class CanonicalArr extends CanonicalValue {
  readonly items: CanonicalValue[];

  constructor(items: CanonicalValue[]) {
    super();
    if (items === null) {
      throw new Error('items must not be null');
    }
    const copy = items.slice();
    for (let i = 0; i < copy.length; i++) {
      if (copy[i] === null) {
        throw new Error('array items must not be null');
      }
    }
    this.items = copy;
  }
}

export class CanonicalEntry {
  readonly key: string;
  readonly value: CanonicalValue;

  constructor(key: string, value: CanonicalValue) {
    if (key === null) {
      throw new Error('key must not be null');
    }
    CanonicalJson.requireUnicodeScalars(key);
    if (value === null) {
      throw new Error('value must not be null');
    }
    this.key = key;
    this.value = value;
  }
}

export class CanonicalObj extends CanonicalValue {
  readonly entries: CanonicalEntry[];

  constructor(entries: CanonicalEntry[]) {
    super();
    if (entries === null) {
      throw new Error('entries must not be null');
    }
    const copy = entries.slice();
    for (let i = 0; i < copy.length; i++) {
      const entry = copy[i];
      if (entry === null) {
        throw new Error('entries must not contain null');
      }
      for (let j = i + 1; j < copy.length; j++) {
        if (entry.key === copy[j].key) {
          throw new Error('duplicate object key "' + entry.key + '" in canonical JSON object');
        }
      }
    }
    this.entries = copy;
  }
}

export class CanonicalJson {
  static nullValue(): CanonicalNull {
    return CanonicalNull.INSTANCE;
  }

  static bool(value: boolean): CanonicalBool {
    return new CanonicalBool(value);
  }

  static intValue(value: number): CanonicalInt {
    return new CanonicalInt(value);
  }

  static number(value: number): CanonicalNum {
    return new CanonicalNum(value);
  }

  static str(value: string): CanonicalStr {
    return new CanonicalStr(value);
  }

  static arr(items: CanonicalValue[]): CanonicalArr {
    return new CanonicalArr(items);
  }

  static e(key: string, value: CanonicalValue): CanonicalEntry {
    return new CanonicalEntry(key, value);
  }

  static obj(entries: CanonicalEntry[]): CanonicalObj {
    return new CanonicalObj(entries);
  }

  // The exact Java Double.toHexString spelling for binary64 values.
  static numberHex(value: number): string {
    if (value !== value) {
      return 'NaN';
    }
    if (value === Infinity) {
      return 'Infinity';
    }
    if (value === -Infinity) {
      return '-Infinity';
    }
    const sign = value < 0 || (value === 0 && 1 / value < 0) ? '-' : '';
    let m = value < 0 ? -value : value;
    if (m === 0) {
      return sign + '0x0.0p0';
    }
    // Normalize to [1, 2) for normals; subnormals stay below 1.
    let exp = 0;
    while (m >= 2) {
      m /= 2;
      exp++;
    }
    while (m < 1) {
      m *= 2;
      exp--;
    }
    // Java renders subnormals with the leading zero digit.
    if (m >= 1) {
      // Normal: 0x1.<13 hex digits>p<exp>.
      const frac = m - 1;
      let digits = CanonicalJson.fractionHexDigits(frac);
      return sign + '0x1.' + digits + 'p' + exp.toString();
    }
    // Subnormal: fraction = m scaled to 2^-52 units.
    let f = m;
    for (let i = 0; i < 52; i++) {
      f *= 2;
    }
    let digits = CanonicalJson.fractionHexDigitsSubnormal(f);
    return sign + '0x0.' + digits + 'p-1022';
  }

  // 13 hex digits of a fraction in [0, 1) expressed in 2^-52 units, trailing
  // zeros trimmed; "0" when the fraction is zero.
  private static fractionHexDigits(frac: number): string {
    let f = frac;
    const digits: string[] = [];
    const hex = '0123456789abcdef';
    for (let i = 0; i < 13; i++) {
      f *= 16;
      const d = Math.floor(f);
      digits.push(hex.charAt(d));
      f = f - d;
    }
    while (digits.length > 1 && digits[digits.length - 1] === '0') {
      digits.pop();
    }
    return digits.join('');
  }

  private static fractionHexDigitsSubnormal(f: number): string {
    const digits: string[] = [];
    const hex = '0123456789abcdef';
    let f2 = f;
    for (let i = 0; i < 13; i++) {
      f2 *= 16;
      const d = Math.floor(f2);
      digits.push(hex.charAt(d));
      f2 = f2 - d;
    }
    while (digits.length > 1 && digits[digits.length - 1] === '0') {
      digits.pop();
    }
    return digits.join('');
  }

  static serializeBytes(value: CanonicalValue): string {
    if (value === null) {
      throw new Error('value must not be null');
    }
    const out: string[] = [];
    CanonicalJson.appendValue(out, value);
    return out.join('');
  }

  static serializeText(value: CanonicalValue): string {
    return CanonicalJson.serializeBytes(value);
  }

  private static appendValue(out: string[], value: CanonicalValue): void {
    if (value instanceof CanonicalNull) {
      out.push('null');
    } else if (value instanceof CanonicalBool) {
      out.push(value.value ? 'true' : 'false');
    } else if (value instanceof CanonicalInt) {
      out.push(value.value.toString());
    } else if (value instanceof CanonicalNum) {
      out.push(CanonicalJson.numberHex(value.value));
    } else if (value instanceof CanonicalStr) {
      CanonicalJson.appendString(out, value.value);
    } else if (value instanceof CanonicalArr) {
      out.push('[');
      for (let i = 0; i < value.items.length; i++) {
        if (i > 0) {
          out.push(',');
        }
        CanonicalJson.appendValue(out, value.items[i]);
      }
      out.push(']');
    } else if (value instanceof CanonicalObj) {
      out.push('{');
      const sorted = value.entries.slice();
      sorted.sort((a: CanonicalEntry, b: CanonicalEntry): number => a.key < b.key ? -1 : (a.key > b.key ? 1 : 0));
      for (let i = 0; i < sorted.length; i++) {
        if (i > 0) {
          out.push(',');
        }
        CanonicalJson.appendString(out, sorted[i].key);
        out.push(':');
        CanonicalJson.appendValue(out, sorted[i].value);
      }
      out.push('}');
    }
  }

  private static appendString(out: string[], s: string): void {
    out.push('"');
    for (let i = 0; i < s.length; i++) {
      const ch = s.charAt(i);
      const cp = ch.charCodeAt(0);
      if (cp === 0x22) {
        out.push('\\"');
      } else if (cp === 0x5c) {
        out.push('\\\\');
      } else if (cp === 0x08) {
        out.push('\\b');
      } else if (cp === 0x0c) {
        out.push('\\f');
      } else if (cp === 0x0a) {
        out.push('\\n');
      } else if (cp === 0x0d) {
        out.push('\\r');
      } else if (cp === 0x09) {
        out.push('\\t');
      } else if (cp < 0x20) {
        out.push('\\u' + ('000' + cp.toString(16)).slice(-4));
      } else {
        out.push(ch);
      }
    }
    out.push('"');
  }

  static requireUnicodeScalars(s: string): void {
    for (let i = 0; i < s.length; i++) {
      const c = s.charCodeAt(i);
      if (c >= 0xd800 && c <= 0xdbff) {
        if (i + 1 >= s.length || s.charCodeAt(i + 1) < 0xdc00 || s.charCodeAt(i + 1) > 0xdfff) {
          throw new Error('string contains an unpaired high surrogate; DEAL strings must be '
            + 'Unicode scalars (offset ' + i + ')');
        }
        i++;
      } else if (c >= 0xdc00 && c <= 0xdfff) {
        throw new Error('string contains an unpaired low surrogate; DEAL strings must be '
          + 'Unicode scalars (offset ' + i + ')');
      }
    }
  }

  // Compact SHA-256 (FIPS 180-4) over UTF-8 bytes; hex digest lowercase.
  static sha256Hex(bytes: string): string {
    if (bytes === null) {
      throw new Error('bytes must not be null');
    }
    const data = CanonicalJson.utf8Bytes(bytes);
    return CanonicalJson.sha256Of(data);
  }

  private static utf8Bytes(s: string): number[] {
    const out: number[] = [];
    for (let i = 0; i < s.length; i++) {
      let cp = s.charCodeAt(i);
      if (cp >= 0xd800 && cp <= 0xdbff && i + 1 < s.length) {
        const lo = s.charCodeAt(i + 1);
        if (lo >= 0xdc00 && lo <= 0xdfff) {
          cp = 0x10000 + ((cp - 0xd800) << 10) + (lo - 0xdc00);
          i++;
        }
      }
      if (cp < 0x80) {
        out.push(cp);
      } else if (cp < 0x800) {
        out.push(0xc0 | (cp >> 6), 0x80 | (cp & 0x3f));
      } else if (cp < 0x10000) {
        out.push(0xe0 | (cp >> 12), 0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f));
      } else {
        out.push(0xf0 | (cp >> 18), 0x80 | ((cp >> 12) & 0x3f),
          0x80 | ((cp >> 6) & 0x3f), 0x80 | (cp & 0x3f));
      }
    }
    return out;
  }

  private static sha256Of(data: number[]): string {
    const k: number[] = [
      0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
      0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
      0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
      0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
      0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
      0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ];
    const h: number[] = [
      0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
    ];
    const len = data.length;
    const bitLen = len * 8;
    const padded: number[] = data.slice();
    padded.push(0x80);
    while ((padded.length % 64) !== 56) {
      padded.push(0);
    }
    for (let i = 7; i >= 0; i--) {
      padded.push(Math.floor(bitLen / Math.pow(2, i * 8)) % 256);
    }
    const w: number[] = new Array<number>(64);
    for (let off = 0; off < padded.length; off += 64) {
      for (let i = 0; i < 16; i++) {
        w[i] = (padded[off + i * 4] * 16777216) + (padded[off + i * 4 + 1] * 65536)
          + (padded[off + i * 4 + 2] * 256) + padded[off + i * 4 + 3];
      }
      for (let i = 16; i < 64; i++) {
        const s0 = CanonicalJson.rotr(w[i - 15], 7) ^ CanonicalJson.rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
        const s1 = CanonicalJson.rotr(w[i - 2], 17) ^ CanonicalJson.rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) | 0;
      }
      let a = h[0]; let b = h[1]; let c = h[2]; let d = h[3];
      let e = h[4]; let f = h[5]; let g = h[6]; let hh = h[7];
      for (let i = 0; i < 64; i++) {
        const s1 = CanonicalJson.rotr(e, 6) ^ CanonicalJson.rotr(e, 11) ^ CanonicalJson.rotr(e, 25);
        const ch = (e & f) ^ (~e & g);
        const t1 = (hh + s1 + ch + k[i] + w[i]) | 0;
        const s0 = CanonicalJson.rotr(a, 2) ^ CanonicalJson.rotr(a, 13) ^ CanonicalJson.rotr(a, 22);
        const maj = (a & b) ^ (a & c) ^ (b & c);
        const t2 = (s0 + maj) | 0;
        hh = g; g = f; f = e; e = (d + t1) | 0;
        d = c; c = b; b = a; a = (t1 + t2) | 0;
      }
      h[0] = (h[0] + a) | 0; h[1] = (h[1] + b) | 0; h[2] = (h[2] + c) | 0; h[3] = (h[3] + d) | 0;
      h[4] = (h[4] + e) | 0; h[5] = (h[5] + f) | 0; h[6] = (h[6] + g) | 0; h[7] = (h[7] + hh) | 0;
    }
    let out = '';
    for (let i = 0; i < 8; i++) {
      out += ('0000000' + (h[i] >>> 0).toString(16)).slice(-8);
    }
    return out;
  }

  private static rotr(x: number, n: number): number {
    return ((x >>> n) | (x << (32 - n))) | 0;
  }
}
