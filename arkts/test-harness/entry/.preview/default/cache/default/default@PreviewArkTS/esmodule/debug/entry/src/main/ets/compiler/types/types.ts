import type { CanonicalClassIdentity } from '../identity/identity';
export abstract class DealType {
}
// -- Primitive singletons --
export class TypeNull extends DealType {
    static readonly INSTANCE: TypeNull = new TypeNull();
}
export class TypeUndefined extends DealType {
    static readonly INSTANCE: TypeUndefined = new TypeUndefined();
}
export class TypeUnknown extends DealType {
    static readonly INSTANCE: TypeUnknown = new TypeUnknown();
}
export class TypeVoid extends DealType {
    static readonly INSTANCE: TypeVoid = new TypeVoid();
}
export class TypeBoolean extends DealType {
    static readonly INSTANCE: TypeBoolean = new TypeBoolean();
}
export class TypeNumber extends DealType {
    static readonly INSTANCE: TypeNumber = new TypeNumber();
}
export class TypeString extends DealType {
    static readonly INSTANCE: TypeString = new TypeString();
}
export class TypeTable extends DealType {
    static readonly INSTANCE: TypeTable = new TypeTable();
}
export class TypeErrorType extends DealType {
    static readonly INSTANCE: TypeErrorType = new TypeErrorType();
}
// -- Compound types --
export class TypeArray extends DealType {
    readonly element: DealType;
    constructor(element: DealType) {
        super();
        if (element === null) {
            throw new Error('element must not be null');
        }
        this.element = element;
    }
}
export class TypeNullable extends DealType {
    readonly inner: DealType;
    readonly admitsNull: boolean;
    readonly admitsUndefined: boolean;
    constructor(inner: DealType, admitsNull: boolean, admitsUndefined: boolean) {
        super();
        if (inner === null || inner instanceof TypeNullable || inner instanceof TypeUnknown
            || inner instanceof TypeVoid || (!admitsNull && !admitsUndefined)
            || (inner instanceof TypeNull && admitsNull)
            || (inner instanceof TypeUndefined && admitsUndefined)) {
            throw new Error('Invalid canonical nullish type');
        }
        this.inner = inner;
        this.admitsNull = admitsNull;
        this.admitsUndefined = admitsUndefined;
    }
}
export class TypeClass extends DealType {
    readonly name: string;
    readonly identity: CanonicalClassIdentity;
    readonly providerModule: string | null;
    constructor(name: string, identity: CanonicalClassIdentity, providerModule: string | null) {
        super();
        if (name === null) {
            throw new Error('name must not be null');
        }
        if (identity === null) {
            throw new Error('identity must not be null');
        }
        this.name = name;
        this.identity = identity;
        this.providerModule = providerModule;
    }
}
export class TypeFunc extends DealType {
    readonly paramTypes: DealType[];
    readonly returnType: DealType;
    readonly isAsync: boolean;
    constructor(paramTypes: DealType[], returnType: DealType, isAsync: boolean) {
        super();
        if (paramTypes === null) {
            throw new Error('paramTypes must not be null');
        }
        if (returnType === null) {
            throw new Error('returnType must not be null');
        }
        this.paramTypes = paramTypes;
        this.returnType = returnType;
        this.isAsync = isAsync;
    }
}
export class Types {
    static canonicalize(type: DealType): DealType {
        if (type === null) {
            throw new Error('type must not be null');
        }
        if (type instanceof TypeNullable) {
            return new TypeNullable(Types.canonicalize(type.inner), type.admitsNull, type.admitsUndefined);
        }
        if (type instanceof TypeArray) {
            return new TypeArray(Types.canonicalize(type.element));
        }
        if (type instanceof TypeFunc) {
            const canonParams: DealType[] = [];
            for (let i = 0; i < type.paramTypes.length; i++) {
                canonParams.push(Types.canonicalize(type.paramTypes[i]));
            }
            const canonRet = Types.canonicalize(type.returnType);
            return new TypeFunc(canonParams, canonRet, type.isAsync);
        }
        return type;
    }
    static equals(a: DealType, b: DealType): boolean {
        if (a === b) {
            return true;
        }
        if (a === null || b === null) {
            return false;
        }
        if (a instanceof TypeArray && b instanceof TypeArray) {
            return Types.equals(a.element, b.element);
        }
        if (a instanceof TypeNullable && b instanceof TypeNullable) {
            return a.admitsNull === b.admitsNull
                && a.admitsUndefined === b.admitsUndefined
                && Types.equals(a.inner, b.inner);
        }
        if (a instanceof TypeClass && b instanceof TypeClass) {
            return a.identity.equals(b.identity) && Types.providerCompatible(a.providerModule, b.providerModule);
        }
        if (a instanceof TypeFunc && b instanceof TypeFunc) {
            if (a.isAsync !== b.isAsync) {
                return false;
            }
            if (!Types.equals(a.returnType, b.returnType)) {
                return false;
            }
            if (a.paramTypes.length !== b.paramTypes.length) {
                return false;
            }
            for (let i = 0; i < a.paramTypes.length; i++) {
                if (!Types.equals(a.paramTypes[i], b.paramTypes[i])) {
                    return false;
                }
            }
            return true;
        }
        // Same singleton class => equal; distinct singleton classes => false.
        if (a instanceof TypeNull) {
            return b instanceof TypeNull;
        }
        if (a instanceof TypeUndefined) {
            return b instanceof TypeUndefined;
        }
        if (a instanceof TypeUnknown) {
            return b instanceof TypeUnknown;
        }
        if (a instanceof TypeVoid) {
            return b instanceof TypeVoid;
        }
        if (a instanceof TypeBoolean) {
            return b instanceof TypeBoolean;
        }
        if (a instanceof TypeNumber) {
            return b instanceof TypeNumber;
        }
        if (a instanceof TypeString) {
            return b instanceof TypeString;
        }
        if (a instanceof TypeTable) {
            return b instanceof TypeTable;
        }
        if (a instanceof TypeErrorType) {
            return b instanceof TypeErrorType;
        }
        return false;
    }
    private static providerCompatible(a: string | null, b: string | null): boolean {
        return a === b;
    }
    static isAssignableFunc(actual: TypeFunc, target: TypeFunc): boolean {
        if (actual.isAsync !== target.isAsync) {
            return false;
        }
        if (Types.equals(actual, target)) {
            return true;
        }
        if (!Types.equals(actual.returnType, target.returnType)) {
            return false;
        }
        const actualCount = actual.paramTypes.length;
        const targetCount = target.paramTypes.length;
        if (actualCount > targetCount) {
            return false;
        }
        for (let i = 0; i < actualCount; i++) {
            if (!Types.equals(actual.paramTypes[i], target.paramTypes[i])) {
                return false;
            }
        }
        return true;
    }
    static isAssignable(actual: DealType, target: DealType): boolean {
        if (target instanceof TypeUnknown) {
            return !(actual instanceof TypeVoid);
        }
        if (Types.equals(actual, target)) {
            return true;
        }
        if (target instanceof TypeNullable) {
            if (actual instanceof TypeNull) {
                return target.admitsNull || target.inner instanceof TypeNull;
            }
            if (actual instanceof TypeUndefined) {
                return target.admitsUndefined || target.inner instanceof TypeUndefined;
            }
            if (actual instanceof TypeNullable) {
                return Types.equals(actual.inner, target.inner)
                    && (!actual.admitsNull || target.admitsNull)
                    && (!actual.admitsUndefined || target.admitsUndefined);
            }
            return Types.equals(actual, target.inner);
        }
        if (actual instanceof TypeFunc && target instanceof TypeFunc) {
            return Types.isAssignableFunc(actual, target);
        }
        return Types.equals(actual, target);
    }
    static crossesClassDeclarations(expected: DealType, actual: DealType): boolean {
        const expectedClass = Types.nonNullClassOrNull(expected);
        const actualClass = Types.nonNullClassOrNull(actual);
        if (expectedClass === null || actualClass === null) {
            return false;
        }
        return expectedClass.name === actualClass.name
            && expectedClass.providerModule !== null
            && actualClass.providerModule !== null
            && expectedClass.providerModule !== actualClass.providerModule;
    }
    private static nonNullClassOrNull(type: DealType): TypeClass | null {
        let current = type;
        while (current instanceof TypeNullable) {
            current = current.inner;
        }
        return current instanceof TypeClass ? current : null;
    }
    static nullable(inner: DealType): TypeNullable {
        return Types.canonicalize(new TypeNullable(inner, true, false)) as TypeNullable;
    }
    static nullableOrSelf(inner: DealType): DealType {
        if (inner === null) {
            throw new Error('inner must not be null');
        }
        return inner instanceof TypeNull || inner instanceof TypeNullable
            ? inner : Types.nullable(inner);
    }
    static withNullish(inner: DealType, isUndefined: boolean, rejectDuplicate: boolean): DealType {
        if (inner instanceof TypeUnknown) {
            return inner;
        }
        let already = isUndefined ? inner instanceof TypeUndefined : inner instanceof TypeNull;
        if (inner instanceof TypeNullable) {
            already = isUndefined
                ? inner.admitsUndefined || inner.inner instanceof TypeUndefined
                : inner.admitsNull || inner.inner instanceof TypeNull;
            if (already) {
                if (rejectDuplicate) {
                    throw new Error('Duplicate nullish member');
                }
                return inner;
            }
            return new TypeNullable(inner.inner, inner.admitsNull || !isUndefined, inner.admitsUndefined || isUndefined);
        }
        if (already) {
            if (rejectDuplicate) {
                throw new Error('Duplicate nullish member');
            }
            return inner;
        }
        if (inner instanceof TypeUndefined && !isUndefined) {
            return new TypeNullable(TypeUndefined.INSTANCE, true, false);
        }
        if (inner instanceof TypeNull && isUndefined) {
            return new TypeNullable(TypeUndefined.INSTANCE, true, false);
        }
        return new TypeNullable(inner, !isUndefined, isUndefined);
    }
    static optionalRead(inner: DealType): DealType {
        return Types.withNullish(inner, true, false);
    }
    static array(element: DealType): TypeArray {
        return Types.canonicalize(new TypeArray(element)) as TypeArray;
    }
    static classType(name: string, identity: CanonicalClassIdentity, providerModule: string | null): TypeClass {
        return new TypeClass(name, identity, providerModule);
    }
    static providerModuleOf(wiringPath: string): string | null {
        return wiringPath === null || wiringPath.length === 0 ? null : wiringPath;
    }
    static func(paramTypes: DealType[], returnType: DealType, isAsync: boolean): TypeFunc {
        return Types.canonicalize(new TypeFunc(paramTypes.slice(), returnType, isAsync)) as TypeFunc;
    }
    static isNull(t: DealType): boolean {
        return t instanceof TypeNull;
    }
}
