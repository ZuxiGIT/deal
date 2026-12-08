// Stable IDs from deal.checker.IntrinsicOperation. Selection belongs to the checker,
// never to a downstream spelling-based resolver. Unsupported baseline operations
// have IDs but are not published until their checker implementation selects them.
export class IntrinsicOperation {
  readonly id: string;

  private constructor(id: string) {
    this.id = id;
  }

  static readonly CONSOLE_LOG = new IntrinsicOperation('console.log');
  static readonly CONSOLE_ERROR = new IntrinsicOperation('console.error');
  static readonly MATH_FLOOR = new IntrinsicOperation('Math.floor');
  static readonly MATH_CEIL = new IntrinsicOperation('Math.ceil');
  static readonly MATH_SQRT = new IntrinsicOperation('Math.sqrt');
  static readonly MATH_ABS = new IntrinsicOperation('Math.abs');
  static readonly MATH_MIN = new IntrinsicOperation('Math.min');
  static readonly MATH_MAX = new IntrinsicOperation('Math.max');
  static readonly MATH_POW = new IntrinsicOperation('Math.pow');
  static readonly MATH_ROUND = new IntrinsicOperation('Math.round');
  static readonly NUMBER_IS_FINITE = new IntrinsicOperation('Number.isFinite');
  static readonly NUMBER_IS_NAN = new IntrinsicOperation('Number.isNaN');
  static readonly DATE_NOW = new IntrinsicOperation('Date.now');
  static readonly ARRAY_IS_ARRAY = new IntrinsicOperation('Array.isArray');
  static readonly ARRAY_FROM = new IntrinsicOperation('Array.from');
  static readonly OBJECT_KEYS = new IntrinsicOperation('Object.keys');
  static readonly JSON_PARSE = new IntrinsicOperation('JSON.parse');
  static readonly JSON_STRINGIFY = new IntrinsicOperation('JSON.stringify');
  static readonly STRING_CONVERT = new IntrinsicOperation('String');
  static readonly NUMBER_CONVERT = new IntrinsicOperation('Number');
  static readonly NUMBER_TO_FIXED = new IntrinsicOperation('Number.prototype.toFixed');
  static readonly ARRAY_PUSH = new IntrinsicOperation('Array.prototype.push');
  static readonly ARRAY_POP = new IntrinsicOperation('Array.prototype.pop');
  static readonly ARRAY_SPLICE = new IntrinsicOperation('Array.prototype.splice');
  static readonly ARRAY_SLICE = new IntrinsicOperation('Array.prototype.slice');
  static readonly ARRAY_CONCAT = new IntrinsicOperation('Array.prototype.concat');
  static readonly ARRAY_INCLUDES = new IntrinsicOperation('Array.prototype.includes');
  static readonly ARRAY_INDEX_OF = new IntrinsicOperation('Array.prototype.indexOf');
  static readonly ARRAY_JOIN = new IntrinsicOperation('Array.prototype.join');
  static readonly ARRAY_MAP = new IntrinsicOperation('Array.prototype.map');
  static readonly ARRAY_FIND = new IntrinsicOperation('Array.prototype.find');
  static readonly ARRAY_FIND_INDEX = new IntrinsicOperation('Array.prototype.findIndex');
  static readonly ARRAY_FILTER = new IntrinsicOperation('Array.prototype.filter');
  static readonly ARRAY_SOME = new IntrinsicOperation('Array.prototype.some');
  static readonly ARRAY_EVERY = new IntrinsicOperation('Array.prototype.every');
  static readonly ARRAY_TO_SORTED = new IntrinsicOperation('Array.prototype.toSorted');
  static readonly STRING_SUBSTRING = new IntrinsicOperation('String.prototype.substring');
  static readonly STRING_SLICE = new IntrinsicOperation('String.prototype.slice');
  static readonly STRING_TO_LOWER_CASE = new IntrinsicOperation('String.prototype.toLowerCase');
  static readonly STRING_TO_UPPER_CASE = new IntrinsicOperation('String.prototype.toUpperCase');
  static readonly STRING_INDEX_OF = new IntrinsicOperation('String.prototype.indexOf');
  static readonly STRING_LAST_INDEX_OF = new IntrinsicOperation('String.prototype.lastIndexOf');
  static readonly STRING_INCLUDES = new IntrinsicOperation('String.prototype.includes');
  static readonly STRING_STARTS_WITH = new IntrinsicOperation('String.prototype.startsWith');
  static readonly STRING_ENDS_WITH = new IntrinsicOperation('String.prototype.endsWith');
  static readonly STRING_REPLACE = new IntrinsicOperation('String.prototype.replace');
  static readonly STRING_SPLIT = new IntrinsicOperation('String.prototype.split');
  static readonly STRING_TRIM = new IntrinsicOperation('String.prototype.trim');
}
