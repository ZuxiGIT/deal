// RuntimeDescriptor — port of deal.semantic.ir.RuntimeDescriptor: the closed
// canonical descriptor family plus the canonical text parser. Enum atoms
// become singleton classes; compound shapes are final classes.

import { ClassId } from './ids';

export class SemanticIrTextDecodeException extends Error {
  constructor(message: string) {
    super(message);
  }
}

export abstract class RuntimeDescriptor {
  abstract canonicalSpecText(): string;

  static nullable(descriptor: RuntimeDescriptor): RuntimeDescriptor {
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    if (descriptor instanceof DescNull || descriptor instanceof DescNullable) {
      return descriptor;
    }
    return new DescNullable(descriptor);
  }

  static optionalRead(descriptor: RuntimeDescriptor): RuntimeDescriptor {
    if (descriptor instanceof DescUnknown || descriptor instanceof DescUndefined) {
      return descriptor;
    }
    if (descriptor instanceof DescNullable) {
      const n = descriptor as DescNullable;
      if (n.inner instanceof DescUndefined) {
        return n;
      }
      return new DescNullable(n.inner, n.admitsNull, true);
    }
    if (descriptor instanceof DescNull) {
      return new DescNullable(DescUndefined.INSTANCE, true, false);
    }
    return new DescNullable(descriptor, false, true);
  }

  static assignable(actual: RuntimeDescriptor, target: RuntimeDescriptor): boolean {
    if (actual instanceof DescNever || target instanceof DescNever) return actual === target;
    if (actual.canonicalSpecText() === target.canonicalSpecText()) return true;
    if (target instanceof DescUnknown) return !(actual instanceof DescVoid);
    if (target instanceof DescNullable) {
      if (actual instanceof DescNull) return target.admitsNull || target.inner instanceof DescNull;
      if (actual instanceof DescUndefined) return target.admitsUndefined || target.inner instanceof DescUndefined;
      if (actual instanceof DescNullable) {
        return (!actual.admitsNull || target.admitsNull) && (!actual.admitsUndefined || target.admitsUndefined)
          && (actual.inner.canonicalSpecText() === target.inner.canonicalSpecText()
            || actual.inner instanceof DescArray && target.inner instanceof DescArray
              && RuntimeDescriptor.assignable(actual.inner, target.inner));
      }
      return actual.canonicalSpecText() === target.inner.canonicalSpecText()
        || actual instanceof DescArray && target.inner instanceof DescArray
          && RuntimeDescriptor.assignable(actual, target.inner);
    }
    return actual instanceof DescArray && target instanceof DescArray && target.readonly
      && RuntimeDescriptor.assignable(actual.element, target.element);
  }

  static requireData(descriptor: RuntimeDescriptor): RuntimeDescriptor {
    if (descriptor === null) {
      throw new Error('descriptor must not be null');
    }
    if (descriptor instanceof DescVoid || descriptor instanceof DescNever) {
      throw new Error(descriptor.canonicalSpecText() + ' outside a function result');
    }
    return descriptor;
  }

  static parseCanonicalText(text: string): RuntimeDescriptor {
    return RuntimeDescriptor.parseComplete(text, false);
  }

  static parseResultText(text: string): RuntimeDescriptor {
    return RuntimeDescriptor.parseComplete(text, true);
  }

  private static parseComplete(text: string, resultPosition: boolean): RuntimeDescriptor {
    if (text === null) {
      throw new Error('text must not be null');
    }
    const pos: number[] = [0];
    const descriptor = RuntimeDescriptor.parseAt(text, pos, resultPosition);
    if (pos[0] !== text.length) {
      throw new SemanticIrTextDecodeException(
        'not a canonical descriptor text (trailing content at offset ' + pos[0] + '): "' + text + '"');
    }
    return descriptor;
  }

  private static parseAt(text: string, pos: number[], resultPosition: boolean): RuntimeDescriptor {
    if (pos[0] >= text.length) {
      throw new SemanticIrTextDecodeException(
        'not a canonical descriptor text (unexpected end): "' + text + '"');
    }
    const c = text.charAt(pos[0]);
    const readonly = text.startsWith('readonly[', pos[0]);
    if (c === '[' || readonly) {
      pos[0] += readonly ? 9 : 1;
      const element = RuntimeDescriptor.parseAt(text, pos, false);
      RuntimeDescriptor.expect(text, pos, ']');
      return new DescArray(element, readonly);
    }
    if (text.startsWith('null|undefined', pos[0])) {
      pos[0] += 'null|undefined'.length;
      return new DescNullable(DescUndefined.INSTANCE, true, false);
    }
    if (c === '?' || c === '!') {
      let admitsNull = c === '?';
      pos[0]++;
      let admitsUndefined = c === '!';
      if (admitsNull && pos[0] < text.length && text.charAt(pos[0]) === '!') {
        admitsUndefined = true;
        pos[0]++;
      }
      const inner = RuntimeDescriptor.parseAt(text, pos, false);
      try {
        return new DescNullable(inner, admitsNull, admitsUndefined);
      } catch (error) {
        throw new SemanticIrTextDecodeException(
          'not a canonical descriptor text (invalid nullable inner): "' + text + '"');
      }
    }
    if (c === '@') {
      let end = pos[0] + 1;
      while (end < text.length && text.charAt(end) !== ')'
          && text.charAt(end) !== ']' && text.charAt(end) !== ',') {
        end++;
      }
      const segment = text.substring(pos[0] + 1, end);
      const slash = segment.lastIndexOf('/');
      if (slash < 0 || slash === segment.length - 1) {
        throw new SemanticIrTextDecodeException(
          'not a canonical descriptor text (class text lacks modulePath/ClassName): "' + text + '"');
      }
      const modulePath = segment.substring(0, slash);
      if (modulePath.length === 0
          || modulePath === '$builtin'
          || modulePath.startsWith('$builtin/')) {
        throw new SemanticIrTextDecodeException(
          "not a canonical descriptor text (the builtin Error class is the bare"
          + " 'Error' atom; an '@' class atom requires a module path): \"" + text + '"');
      }
      try {
        const classId = new ClassId(modulePath, segment.substring(slash + 1));
        pos[0] = end;
        return new DescClass(classId);
      } catch (error) {
        throw new SemanticIrTextDecodeException(
          'not a canonical descriptor text (invalid class identity): "' + text + '"');
      }
    }
    if (c === 'a' && text.startsWith('async(', pos[0])) {
      pos[0] += 'async'.length;
      return RuntimeDescriptor.parseFunc(text, pos, true);
    }
    if (c === '(') {
      return RuntimeDescriptor.parseFunc(text, pos, false);
    }
    const fixed: string[] = ['null', 'undefined', 'unknown', 'void', 'never', 'boolean', 'number', 'string',
      'record[string]', 'record'];
    const mapped: RuntimeDescriptor[] = [
      DescNull.INSTANCE, DescUndefined.INSTANCE, DescUnknown.INSTANCE, DescVoid.INSTANCE, DescNever.INSTANCE,
      DescBoolean.INSTANCE, DescNumber.INSTANCE, DescString.INSTANCE, DescTable.STRING, DescTable.INSTANCE];
    for (let i = 0; i < fixed.length; i++) {
      if (text.startsWith(fixed[i], pos[0])) {
        const end = pos[0] + fixed[i].length;
        if (end === text.length || text.charAt(end) === ')'
            || text.charAt(end) === ']' || text.charAt(end) === ',') {
          if ((mapped[i] instanceof DescVoid || mapped[i] instanceof DescNever) && !resultPosition) {
            throw new SemanticIrTextDecodeException(fixed[i] + ' outside a function result: ' + text);
          }
          pos[0] = end;
          return mapped[i];
        }
      }
    }
    if (text.startsWith('Error', pos[0])) {
      const end = pos[0] + 'Error'.length;
      if (end === text.length || text.charAt(end) === ')'
          || text.charAt(end) === ']' || text.charAt(end) === ',') {
        pos[0] = end;
        return new DescClass(ClassId.ERROR);
      }
    }
    throw new SemanticIrTextDecodeException(
      'not a canonical descriptor text at offset ' + pos[0] + ': "' + text + '"');
  }

  private static parseFunc(text: string, pos: number[], isAsync: boolean): RuntimeDescriptor {
    RuntimeDescriptor.expect(text, pos, '(');
    const params: RuntimeDescriptor[] = [];
    RuntimeDescriptor.requireMore(text, pos);
    if (text.charAt(pos[0]) !== ')') {
      while (true) {
        params.push(RuntimeDescriptor.parseAt(text, pos, false));
        RuntimeDescriptor.requireMore(text, pos);
        if (text.charAt(pos[0]) === ',') {
          pos[0]++;
          continue;
        }
        break;
      }
    }
    RuntimeDescriptor.expect(text, pos, ')');
    RuntimeDescriptor.expect(text, pos, '-');
    RuntimeDescriptor.expect(text, pos, '>');
    const returnType = RuntimeDescriptor.parseAt(text, pos, true);
    return new DescFunc(params, returnType, isAsync);
  }

  private static requireMore(text: string, pos: number[]): void {
    if (pos[0] >= text.length) {
      throw new SemanticIrTextDecodeException(
        'not a canonical descriptor text (unexpected end): "' + text + '"');
    }
  }

  private static expect(text: string, pos: number[], expected: string): void {
    if (pos[0] >= text.length || text.charAt(pos[0]) !== expected) {
      throw new SemanticIrTextDecodeException(
        "not a canonical descriptor text (expected '" + expected + "' at offset "
        + pos[0] + '): "' + text + '"');
    }
    pos[0]++;
  }
}

export class DescNull extends RuntimeDescriptor {
  static readonly INSTANCE: DescNull = new DescNull();

  canonicalSpecText(): string {
    return 'null';
  }
}

export class DescUndefined extends RuntimeDescriptor {
  static readonly INSTANCE: DescUndefined = new DescUndefined();

  canonicalSpecText(): string {
    return 'undefined';
  }
}

export class DescUnknown extends RuntimeDescriptor {
  static readonly INSTANCE: DescUnknown = new DescUnknown();

  canonicalSpecText(): string {
    return 'unknown';
  }
}

export class DescVoid extends RuntimeDescriptor {
  static readonly INSTANCE: DescVoid = new DescVoid();

  canonicalSpecText(): string {
    return 'void';
  }
}

export class DescNever extends RuntimeDescriptor {
  static readonly INSTANCE: DescNever = new DescNever();

  canonicalSpecText(): string {
    return 'never';
  }
}

export class DescBoolean extends RuntimeDescriptor {
  static readonly INSTANCE: DescBoolean = new DescBoolean();

  canonicalSpecText(): string {
    return 'boolean';
  }
}

export class DescNumber extends RuntimeDescriptor {
  static readonly INSTANCE: DescNumber = new DescNumber();

  canonicalSpecText(): string {
    return 'number';
  }
}

export class DescString extends RuntimeDescriptor {
  static readonly INSTANCE: DescString = new DescString();

  canonicalSpecText(): string {
    return 'string';
  }
}

export class DescTable extends RuntimeDescriptor {
  static readonly INSTANCE: DescTable = new DescTable(DescUnknown.INSTANCE);
  static readonly STRING: DescTable = new DescTable(DescString.INSTANCE);
  readonly valueDescriptor: RuntimeDescriptor;

  private constructor(valueDescriptor: RuntimeDescriptor) {
    super();
    this.valueDescriptor = valueDescriptor;
  }

  canonicalSpecText(): string {
    return this === DescTable.STRING ? 'record[string]' : 'record';
  }
}

export class DescClass extends RuntimeDescriptor {
  readonly classId: ClassId;

  constructor(classId: ClassId) {
    super();
    if (classId === null) {
      throw new Error('classId must not be null');
    }
    this.classId = classId;
  }

  canonicalSpecText(): string {
    return this.classId.text();
  }
}

export class DescArray extends RuntimeDescriptor {
  readonly element: RuntimeDescriptor;
  readonly readonly: boolean;

  constructor(element: RuntimeDescriptor, readonly: boolean = false) {
    super();
    this.element = RuntimeDescriptor.requireData(element);
    this.readonly = readonly;
  }

  canonicalSpecText(): string {
    return (this.readonly ? 'readonly[' : '[') + this.element.canonicalSpecText() + ']';
  }
}

export class DescNullable extends RuntimeDescriptor {
  readonly inner: RuntimeDescriptor;
  readonly admitsNull: boolean;
  readonly admitsUndefined: boolean;

  constructor(inner: RuntimeDescriptor, admitsNull?: boolean, admitsUndefined?: boolean) {
    super();
    const nullFlag = admitsNull === undefined ? true : admitsNull;
    const undefFlag = admitsUndefined === undefined ? false : admitsUndefined;
    if (inner === null) {
      throw new Error('inner must not be null');
    }
    if (inner instanceof DescNullable || inner instanceof DescUnknown || inner instanceof DescVoid || inner instanceof DescNever
        || (!nullFlag && !undefFlag)
        || (inner instanceof DescNull && nullFlag)
        || (inner instanceof DescUndefined && undefFlag)) {
      throw new Error('Invalid canonical nullish descriptor');
    }
    this.inner = inner;
    this.admitsNull = nullFlag;
    this.admitsUndefined = undefFlag;
  }

  canonicalSpecText(): string {
    if (this.inner instanceof DescUndefined && this.admitsNull) {
      return 'null|undefined';
    }
    return (this.admitsNull ? '?' : '') + (this.admitsUndefined ? '!' : '')
      + this.inner.canonicalSpecText();
  }
}

export class DescFunc extends RuntimeDescriptor {
  readonly paramTypes: RuntimeDescriptor[];
  readonly returnType: RuntimeDescriptor;
  readonly isAsync: boolean;

  constructor(paramTypes: RuntimeDescriptor[], returnType: RuntimeDescriptor, isAsync?: boolean) {
    super();
    for (const parameter of paramTypes) {
      RuntimeDescriptor.requireData(parameter);
    }
    this.paramTypes = paramTypes.slice();
    if (returnType === null) {
      throw new Error('returnType must not be null');
    }
    this.returnType = returnType;
    this.isAsync = isAsync === undefined ? false : isAsync;
  }

  canonicalSpecText(): string {
    let sb = '';
    if (this.isAsync) {
      sb += 'async';
    }
    sb += '(';
    for (let i = 0; i < this.paramTypes.length; i++) {
      if (i > 0) {
        sb += ',';
      }
      sb += this.paramTypes[i].canonicalSpecText();
    }
    sb += ')->' + this.returnType.canonicalSpecText();
    return sb;
  }
}
