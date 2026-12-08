// Java 25 Double.toString decimal selection, using exact decimal integer
// arithmetic rather than the host's (different) Number::toString selection.
// A binary64 has at most 1074 fractional binary places and needs at most 17
// significant decimal digits to round-trip. No bigint or native dependency.
export class JavaDouble {
  static toString(value: number): string {
    if (Number.isNaN(value)) { return 'NaN'; }
    const negative: boolean = value < 0 || value === 0 && 1 / value < 0;
    const sign: string = negative ? '-' : '';
    const magnitude: number = Math.abs(value);
    if (magnitude === Infinity) { return sign + 'Infinity'; }
    if (magnitude === 0) { return sign + '0.0'; }

    let normalized: number = magnitude;
    let binaryExponent: number = 0;
    while (normalized >= 2) { normalized /= 2; binaryExponent++; }
    while (normalized < 1) { normalized *= 2; binaryExponent--; }
    // This integer is exact and within Number's safe-integer range.
    let exact: string = String(normalized * 4503599627370496);
    binaryExponent -= 52;
    let scale: number = 0;
    if (binaryExponent < 0) {
      scale = -binaryExponent;
      for (let i: number = 0; i < scale; i++) { exact = JavaDouble.multiply(exact, 5); }
    } else {
      for (let i: number = 0; i < binaryExponent; i++) { exact = JavaDouble.multiply(exact, 2); }
    }

    // At the first admitted length, the only possible closest decimals are
    // the two neighbours bracketing the exact value. Testing both also handles
    // asymmetric rounding intervals at powers of two. Starting at two digits
    // implements Java's union of length-one and length-two candidates.
    for (let precision: number = 2; precision <= 17; precision++) {
      const count: number = Math.min(precision, exact.length);
      const lower: string = exact.substring(0, count);
      const upper: string = JavaDouble.increment(lower);
      const exponent: number = exact.length - count - scale;
      const lowerMatches: boolean = Number(lower + 'e' + exponent) === magnitude;
      const upperMatches: boolean = Number(upper + 'e' + exponent) === magnitude;
      if (!lowerMatches && !upperMatches) { continue; }
      let chosen: string = lower;
      if (!lowerMatches) {
        chosen = upper;
      } else if (upperMatches) {
        const remainder: string = exact.substring(count);
        const halfway: string = remainder.length === 0 ? '' : '5' + '0'.repeat(remainder.length - 1);
        if (remainder.length > 0 && (remainder > halfway || remainder === halfway
            && (lower.charCodeAt(lower.length - 1) - 0x30) % 2 !== 0)) {
          chosen = upper;
        }
      }
      return sign + JavaDouble.format(chosen, exponent);
    }
    throw new Error('Binary64 decimal selection did not round-trip');
  }

  private static multiply(digits: string, factor: number): string {
    const result: string[] = new Array<string>(digits.length);
    let carry: number = 0;
    for (let i: number = digits.length - 1; i >= 0; i--) {
      const product: number = (digits.charCodeAt(i) - 0x30) * factor + carry;
      result[i] = String(product % 10);
      carry = Math.floor(product / 10);
    }
    return (carry === 0 ? '' : String(carry)) + result.join('');
  }

  private static increment(digits: string): string {
    let end: number = digits.length;
    while (end > 0 && digits.charCodeAt(end - 1) === 0x39) { end--; }
    if (end === 0) { return '1' + '0'.repeat(digits.length); }
    return digits.substring(0, end - 1) + String(digits.charCodeAt(end - 1) - 0x30 + 1)
      + '0'.repeat(digits.length - end);
  }

  private static format(digits: string, exponent: number): string {
    while (digits.length > 1 && digits.endsWith('0')) {
      digits = digits.substring(0, digits.length - 1);
      exponent++;
    }
    const scientificExponent: number = digits.length + exponent - 1;
    if (scientificExponent < -3 || scientificExponent >= 7) {
      return digits.substring(0, 1) + '.' + (digits.length === 1 ? '0' : digits.substring(1))
        + 'E' + scientificExponent;
    }
    const point: number = digits.length + exponent;
    if (point <= 0) { return '0.' + '0'.repeat(-point) + digits; }
    if (point >= digits.length) { return digits + '0'.repeat(point - digits.length) + '.0'; }
    return digits.substring(0, point) + '.' + digits.substring(point);
  }
}
